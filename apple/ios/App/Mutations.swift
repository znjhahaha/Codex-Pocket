import Foundation
import PocketCore

extension PocketModel {
    @discardableResult
    func mutate(_ action: WireAction, scope: String, draft: String = "", id: String = UUID().uuidString) async throws -> JSON {
        guard online, let computer, let store else { throw PocketError.unavailable("连接电脑后可继续，输入已保留。") }
        if let blocking = try await store.outbox(computer: computer.id).first(where: { $0.state.unresolved && ($0.scope == scope || $0.scope == "global") }) { throw PocketError.uncertain(blocking.id) }
        let entry = OutboxEntry(computer: computer.id, scope: scope, action: action, draft: draft, id: id)
        try await store.enqueue(entry); try await refreshOutbox()
        return try await dispatch(id)
    }
    func dispatch(_ id: String) async throws -> JSON {
        guard online, let connection, let store, let computer else { throw PocketError.unavailable("连接电脑后可继续。") }
        let ticket = generation
        guard let entry = try await store.claim(id) else { throw PocketError.uncertain(id) }
        guard entry.computer == computer.id, generation == ticket, self.connection === connection else {
            try await store.settle(id, state: .rejected)
            throw PocketError.staleConnection
        }
        do {
            guard entry.computer == computer.id, generation == ticket else { throw PocketError.staleConnection }
            var params = entry.params
            if entry.method.hasPrefix("assistant/") || entry.method.hasPrefix("session/") || entry.method.hasPrefix("thread/access/") || entry.method == "runtime/ensure" { params["commandId"] = .string(id) }
            let value = try await connection.request(method: entry.method, params: params, commandID: id, timeout: 20_000)
            let assistantReceipt = entry.method == "assistant/send" || entry.method.hasPrefix("assistant/v2/conversation/")
            let status: String
            if assistantReceipt {
                status = Admission.assistantReceipt(value, commandID: id).rawValue
            } else { status = value["status"].string }
            if status == "rejected" { try await store.settle(id, state: .rejected, result: value); throw DefiniteRejection(code: "rejected") }
            if ["unknown", "submitted", "awaiting_confirmation"].contains(status) ||
                (assistantReceipt && status != "accepted") {
                throw PocketError.uncertain(id)
            }
            try await store.settle(id, state: .accepted, result: value)
            if !entry.draft.isEmpty { try await store.consumeDraft(scope: entry.scope, sent: entry.draft) }
            if generation == ticket { try await refreshOutbox() }
            return value
        } catch let refusal as DefiniteRejection {
            try await store.settle(id, state: .rejected); if generation == ticket { try await refreshOutbox() }; throw refusal
        } catch {
            try await store.settle(id, state: .unknown); if generation == ticket { try await refreshOutbox() }
            throw PocketError.uncertain(id)
        }
    }
    func refreshOutbox() async throws { if let computer, let store { outbox = try await store.outbox(computer: computer.id) } }
    func reconcileCommands() async throws {
        guard let store, let computer else { return }
        for entry in try await store.outbox(computer: computer.id) where entry.state.unresolved {
            let result = try await read("commands/status", ["commandId": .string(entry.id)])
            let status = result["status"].string
            if status == "accepted" || status == "rejected" {
                try await store.settle(entry.id, state: status == "accepted" ? .accepted : .rejected, result: result)
                if status == "accepted", !entry.draft.isEmpty { try await store.consumeDraft(scope: entry.scope, sent: entry.draft) }
            }
            // not_found and unknown remain unresolved: absence is not proof of no side effects.
        }
        try await refreshOutbox()
    }
    func send(steer: Bool = false) async throws {
        guard let selected else { return }
        let ticket = selection, text = draft, attachments = attachmentInputs, sendSettings = settings
        let chat = try await requireAccess(selected)
        guard selection == ticket else { throw PocketError.staleConnection }
        let model = models.first { $0.id == settings.model }
        if settings.plan && settings.model == nil { throw PocketError.unavailable("请先选择 Plan 使用的模型。") }
        if settings.fast && (model?.fast != true || selectedRuntime?.field("serviceTier", method: "thread/settings/update") != true) { throw PocketError.unavailable("当前模型或运行端尚未提供 Fast。") }
        let action = try Payloads.send(chat: chat, text: StashText.wire(text, notes: notes), input: attachments, activeTurn: timeline.activeTurn, steer: steer, settings: sendSettings, clientID: UUID().uuidString)
        guard supports(action.params["method"].string) else { throw PocketError.unavailable("电脑端暂不支持这次发送方式。") }
        await saveDrafts()
        let reply = try await mutate(action, scope: chat.id, draft: text)
        if self.selected?.id == chat.id {
            if settings == sendSettings { pendingSettings = false }
            if draft == text { updateDraft("") }
            if attachmentInputs == attachments { attachmentInputs = []; attachmentNames = [] }
            let turn = reply["turn"]["id"].optionalString ?? reply["turnId"].optionalString
            if let turn, !timeline.completedTurns.contains(turn), timeline.activeTurn == nil { timeline.activeTurn = turn }
            await saveDrafts(); try await loadHistory(); try await loadQueue()
        }
    }
    func stopTurn() async throws {
        guard let chat = selected, let turn = timeline.activeTurn else { return }
        _ = try await mutate(Payloads.native(runtime: chat.runtimeID, method: "turn/interrupt", params: ["threadId": .string(chat.key.thread), "turnId": .string(turn)]), scope: "stop:\(chat.id):\(turn)")
    }
    func respond(_ approval: PendingApproval, response: JSON) async throws {
        guard online, approvals.contains(where: { $0.id == approval.id && !$0.deliveryPending }), !outbox.contains(where: { $0.scope == "approval:" + approval.id && $0.state.unresolved }) else {
            throw PocketError.unavailable("这项回答已提交或请求已经结束。")
        }
        if let i = approvals.firstIndex(where: { $0.id == approval.id }) { approvals[i].deliveryPending = true }
        do { _ = try await mutate(Payloads.approval(approval, response: response), scope: "approval:" + approval.id); try await synchronize() }
        catch let e as DefiniteRejection { try await synchronize(); throw e }
    }
    func queueAction(_ method: String, id: String, text: String? = nil) async throws {
        guard let selected else { return }; let chat = try await requireAccess(selected)
        var params: JSON = ["threadId": .string(chat.key.thread), "queuedSubmissionId": .string(id)]
        if let text, let old = queue.first(where: { $0["id"].string == id }) {
            params["input"] = .array([["type": "text", "text": .string(StashText.wire(text, notes: notes))]] + old["input"].array.filter { $0["type"].string != "text" })
        }
        _ = try await mutate(Payloads.native(runtime: chat.runtimeID, method: method, params: params), scope: chat.id)
        try await loadQueue()
    }
    func steerQueued(_ id: String) async throws {
        guard let selected, let entry = queue.first(where: { $0["id"].string == id }), let turn = timeline.activeTurn else { return }
        let chat = try await requireAccess(selected)
        _ = try await mutate(Payloads.native(runtime: chat.runtimeID, method: "turn/steer", params: ["threadId": .string(chat.key.thread), "expectedTurnId": .string(turn), "clientUserMessageId": .string(UUID().uuidString), "input": entry["input"]]), scope: chat.id)
        try await queueAction("thread/queue/delete", id: id)
    }
    func moveQueued(_ id: String, delta: Int) async throws {
        guard let selected, let index = queue.firstIndex(where: { $0["id"].string == id }), queue.indices.contains(index + delta) else { return }
        let chat = try await requireAccess(selected)
        var ordered = queue; ordered.swapAt(index, index + delta)
        _ = try await mutate(Payloads.native(runtime: chat.runtimeID, method: "thread/queue/reorder", params: ["threadId": .string(chat.key.thread), "queuedSubmissionIds": .array(ordered.map { $0["id"] })]), scope: chat.id)
        try await loadQueue()
    }
    func rename(_ chat: Chat, name: String) async throws {
        let owned = try await requireAccess(chat)
        _ = try await mutate(Payloads.native(runtime: owned.runtimeID, method: "thread/name/set", params: ["threadId": .string(chat.key.thread), "name": .string(name)]), scope: chat.id)
        try await loadChats()
    }
    func archive(_ chat: Chat) async throws {
        let owned = try await requireAccess(chat)
        _ = try await mutate(Payloads.native(runtime: owned.runtimeID, method: chat.archived ? "thread/unarchive" : "thread/archive", params: ["threadId": .string(chat.key.thread)]), scope: chat.id)
        await closeChat(); try await loadChats()
    }
    func addInputAttachment(url: URL) async throws {
        guard let chat = selected else { return }
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard data.count <= 20 * 1024 * 1024 else { throw PocketError.unavailable("附件请控制在 20 MB 内。") }
        let ext = url.pathExtension.lowercased()
        if ["txt", "md", "swift", "rs", "kt", "json", "log", "csv", "patch", "diff"].contains(ext), let text = String(data: data, encoding: .utf8) {
            attachmentInputs.append(["type": "text", "text": .string("附件：\(url.lastPathComponent)\n\n\(text)")])
        } else {
            let mime: String
            switch ext { case "png": mime = "image/png"; case "jpg", "jpeg": mime = "image/jpeg"; case "webp": mime = "image/webp"; case "gif": mime = "image/gif"; default: throw PocketError.unavailable("对话可附加图片和文本文件，其他文档可先存到灵感。") }
            let result = try await mutate(WireAction("attachment/upload", ["name": .string(url.lastPathComponent), "mime": .string(mime), "base64": .string(data.base64EncodedString())]), scope: "upload:" + UUID().uuidString)
            guard !result["attachmentId"].string.isEmpty else { throw PocketError.protocolFailure("attachment_id") }
            guard selected?.id == chat.id else { throw PocketError.staleConnection }
            attachmentInputs.append(["type": "pocketImage", "attachmentId": result["attachmentId"]])
        }
        attachmentNames.append(url.lastPathComponent); await saveDrafts()
    }
    func prepareEdit(_ item: TimelineItem) async throws {
        guard let selected else { return }; let chat = try await requireAccess(selected)
        guard timeline.activeTurn == nil, item.kind == "userMessage" else { throw PocketError.unavailable("请等本轮结束后再编辑。") }
        let reply = try await read("thread/edit/prepare", ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread), "turnId": .string(item.turnID), "itemId": .string(item.itemID)])
        guard self.selected?.id == chat.id, reply["threadId"].string == chat.key.thread, reply["turnId"].string == item.turnID, reply["itemId"].string == item.itemID, reply["allowed"].bool, !reply["editToken"].string.isEmpty else { throw PocketError.unavailable("这条消息目前不能编辑。") }
        edit = MessageEdit(item: item, text: reply["text"].string, preparation: reply, scope: chat.id)
        try await persistEdit()
    }
    func persistEdit() async throws {
        guard let edit, let store else { return }
        let value: JSON = ["item": edit.item.raw, "turnId": .string(edit.item.turnID), "text": .string(edit.text), "preparation": edit.preparation, "reverted": .bool(edit.reverted)]
        try await store.put(value, bucket: "edit", key: edit.scope)
    }
    func cancelEdit() async throws {
        guard let edit, !outbox.contains(where: { $0.scope == edit.scope && $0.state.unresolved }) else { throw PocketError.unavailable("正在等待这次编辑的结果。") }
        if let store { try await store.remove(bucket: "edit", key: edit.scope) }; self.edit = nil
    }
    func submitEdit() async throws {
        guard let selected, var edit, edit.scope == selected.id else { return }
        let chat = try await requireAccess(selected)
        guard timeline.activeTurn == nil else { throw PocketError.unavailable("请等本轮结束后再编辑。") }
        try await persistEdit()
        if !edit.reverted {
            let reply = try await mutate(WireAction("thread/edit/revert", ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread), "turnId": .string(edit.item.turnID), "itemId": .string(edit.item.itemID), "version": edit.preparation["version"], "editToken": edit.preparation["editToken"]]), scope: chat.id)
            guard reply["status"].string == "reverted", reply["threadId"].string == chat.key.thread else { throw PocketError.protocolFailure("edit_revert") }
            edit.reverted = true; self.edit = edit; try await persistEdit()
        }
        let inner: JSON = ["threadId": .string(chat.key.thread), "clientUserMessageId": .string(UUID().uuidString), "input": [["type": "text", "text": .string(StashText.wire(edit.text, notes: notes))]]]
        let params: JSON = ["runtimeId": .string(chat.runtimeID), "method": "turn/start", "preparedInput": edit.preparation["editToken"], "params": inner.merging(settings.fields)]
        _ = try await mutate(WireAction("codex/request", params), scope: chat.id)
        try await store?.remove(bucket: "edit", key: chat.id); self.edit = nil; try await loadHistory()
    }
    func media(_ media: JSON) async throws -> Data {
        guard let chat = selected else { throw PocketError.staleConnection }; let ticket = selection
        let id = media["mediaId"].string
        guard !id.isEmpty, ["ready", "recoverable"].contains(media["status"].string) else { throw PocketError.unavailable("这张图片已过期或暂不可读取。") }
        var accumulator = MediaAccumulator(id: id)
        while !accumulator.complete {
            let params: JSON = ["runtimeId": .string(media["runtimeId"].optionalString ?? chat.runtimeID), "threadId": .string(chat.key.thread), "turnId": media["turnId"], "itemId": media["itemId"], "mediaId": .string(id), "offset": .integer(Int64(accumulator.data.count)), "maxBytes": 196608]
            let chunk = try await read("thread/media/read", params)
            guard ticket == selection else { throw PocketError.staleConnection }; try accumulator.append(chunk)
        }
        return accumulator.data
    }
}
