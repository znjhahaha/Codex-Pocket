import Foundation
import PocketCore

extension PocketModel {
    @discardableResult
    func mutate(_ action: WireAction, scope: String, draft: String = "", id: String = UUID().uuidString, draftRevision: UInt64? = nil, attachmentIDs: Set<String>? = nil, referenceContext: ReferenceContext? = nil) async throws -> JSON {
        guard online, let computer, let store else { throw PocketError.unavailable("连接电脑后可继续，输入已保留。") }
        if let referenceContext { try checkReferenceContext(referenceContext) }
        if let blocking = try await store.outbox(computer: computer.id).first(where: { $0.state.unresolved && ($0.scope == scope || $0.scope == "global") }) { throw PocketError.uncertain(blocking.id) }
        if let referenceContext { try checkReferenceContext(referenceContext) }
        let entry = OutboxEntry(computer: computer.id, scope: scope, action: action, draft: draft, id: id, draftRevision: draftRevision, attachmentIDs: attachmentIDs)
        try await store.enqueue(entry); try await refreshOutbox()
        do { if let referenceContext { try checkReferenceContext(referenceContext) } }
        catch { try await store.settle(id, state: .rejected); throw error }
        return try await dispatch(id, referenceContext: referenceContext)
    }
    func dispatch(_ id: String, referenceContext: ReferenceContext? = nil) async throws -> JSON {
        guard online, let store, let computer else { throw PocketError.unavailable("连接电脑后可继续。") }
        let connection = connection
        #if DEBUG
        let fixture = testFixture ? referenceFixture : nil
        guard connection != nil || fixture != nil else { throw PocketError.unavailable("连接电脑后可继续。") }
        #else
        guard connection != nil else { throw PocketError.unavailable("连接电脑后可继续。") }
        #endif
        let ticket = generation
        var preparedParams: JSON?
        if let waiting = try await store.entry(id), waiting.method == "assistant/send", waiting.state == .waiting,
           waiting.attachmentIDs?.isEmpty == false {
            guard waiting.computer == computer.id, generation == ticket, self.connection === connection else { throw PocketError.staleConnection }
            // Keep the message waiting while separately journaled uploads settle.
            // Submitted/unknown messages never enter preparation or get replayed.
            preparedParams = try await prepareAssistantSend(waiting)
            guard generation == ticket, self.computer?.id == computer.id, self.connection === connection else { throw PocketError.staleConnection }
        }
        guard let entry = try await store.claim(id) else { throw PocketError.uncertain(id) }
        guard entry.computer == computer.id, generation == ticket, self.connection === connection else {
            try await store.settle(id, state: .rejected)
            throw PocketError.staleConnection
        }
        // Failure before transport is definite. Do not turn a stale catalog scope into an uncertain write.
        do { if let referenceContext { try checkReferenceContext(referenceContext) } }
        catch { try await store.settle(id, state: .rejected); throw error }
        do {
            guard entry.computer == computer.id, generation == ticket else { throw PocketError.staleConnection }
            var params = preparedParams ?? entry.params
            if entry.method.hasPrefix("assistant/") || entry.method.hasPrefix("session/") || entry.method.hasPrefix("thread/access/") || entry.method == "runtime/ensure" { params["commandId"] = .string(id) }
            let value: JSON
            #if DEBUG
            if let fixture { value = try fixture.write(entry.method, params: params, commandID: id) }
            else { value = try await connection!.request(method: entry.method, params: params, commandID: id, timeout: 20_000) }
            #else
            value = try await connection!.request(method: entry.method, params: params, commandID: id, timeout: 20_000)
            #endif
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
            if entry.method == "devices/revoke", let target = PairedDevice(["id": entry.params["deviceId"]]) { try target.verifyRevocation(value) }
            try await store.settle(id, state: .accepted, result: value)
            try await acknowledgeDraft(entry)
            if generation == ticket { try await refreshOutbox() }
            return value
        } catch let refusal as DefiniteRejection {
            try await store.settle(id, state: .rejected); if generation == ticket { try await refreshOutbox() }; throw refusal
        } catch {
            try await store.settle(id, state: .unknown); if generation == ticket { try await refreshOutbox() }
            throw PocketError.uncertain(id)
        }
    }
    func refreshOutbox() async throws {
        guard let computer, let store else { return }
        let entries = try await store.outbox(computer: computer.id)
        if self.computer?.id == computer.id { outbox = entries }
    }
    func reconcileCommands() async throws {
        guard let store, let computer, let client = connection else { return }
        let link = generation
        for entry in try await store.outbox(computer: computer.id) where entry.state.unresolved {
            guard generation == link, self.computer?.id == computer.id else { throw PocketError.staleConnection }
            let receipt: CommandReceipt
            do { receipt = try await CommandRecovery.read(transport: client, commandID: entry.id) }
            catch let refusal as DefiniteRejection where ["not_found", "unknown", "remote_error"].contains(refusal.code) { continue }
            guard generation == link, connection === client, self.computer?.id == computer.id else { throw PocketError.staleConnection }
            if let state = receipt.terminalState {
                try await store.settle(entry.id, state: state, result: receipt.raw)
                if state == .accepted { try await acknowledgeDraft(entry) }
                if state == .accepted { await confirmTerminalStop(entry) }
                await settlePlan(entry: entry, accepted: state == .accepted)
            }
            // not_found and unknown remain unresolved: absence is not proof of no side effects.
        }
        guard generation == link, self.computer?.id == computer.id else { throw PocketError.staleConnection }
        try await refreshOutbox()
        for entry in outbox where entry.state == .accepted && (entry.draftRevision != nil || entry.attachmentIDs != nil) { try await acknowledgeDraft(entry) }
        if edit != nil { try await reconcileEdit() }
    }
    func acknowledgeDraft(_ entry: OutboxEntry) async throws {
        guard let store else { return }
        // Publish the receipt fence before suspending: a read already returning from SQLite must
        // not restore the accepted text while its cleanup waits for the store actor.
        if !entry.draft.isEmpty, let revision = entry.draftRevision { admitDraftReceipt(scope: entry.scope, nextRevision: revision &+ 1) }
        try await acknowledgeAttachments(entry)
        guard !entry.draft.isEmpty else { return }
        // Receipts from before versioned drafts can only consume an unedited legacy draft.
        let sentRevision = entry.draftRevision ?? 0
        if let next = try await store.consumeDraft(scope: entry.scope, sent: entry.draft, revision: sentRevision) {
            admitDraftReceipt(scope: entry.scope, nextRevision: next)
        }
        guard computer?.id == entry.computer else { return }
        if selected?.id == entry.scope, draft == entry.draft, sentRevision == draftRevision, restoringDraft == nil {
            updateDraft("")
        }
        if assistantScope == entry.scope, assistantDraft == entry.draft, sentRevision == assistantDraftRevision, restoringAssistantDraftScope == nil {
            updateAssistantDraft("")
        }
    }
    func send(steer: Bool = false, task: Follow? = nil) async throws {
        guard let selected else { return }
        // What addresses members of the conversation's team goes to them, each in its own conversation, and not to the lead.
        if task == nil, let room = teamFor(selected) {
            let members = TeamMentions.addressed(draft, names: room.members.map(\.name))
            if !members.isEmpty { try await teamSend(selected, text: draft, members: members); return }
        }
        // A followed task continues in its own conversation and only with a new turn, never by steering the one running.
        if let task, task.thread != selected.key || timeline.activeTurn != nil { return }
        let ticket = selection, link = generation, text = draft, attachments = attachmentDraft, sendSettings = settings, sentRevision = draftRevision
        let references = ReferenceDraft(text: text, spans: draftReferences)
        let referenceContext = references.spans.isEmpty ? nil : try self.referenceContext(draftRevision: sentRevision)
        let chat = try await requireAccess(selected)
        guard selection == ticket else { throw PocketError.staleConnection }
        let model = models.first { $0.id == settings.model }
        if settings.plan && settings.model == nil { throw PocketError.unavailable("请先选择 Plan 使用的模型。") }
        if settings.fast && (model?.fast != true || selectedRuntime?.field("serviceTier", method: "thread/settings/update") != true) { throw PocketError.unavailable("当前模型或运行端尚未提供 Fast。") }
        let prepared: PreparedReferences
        if let referenceContext { prepared = try await prepareReferences(references, context: referenceContext) }
        else { prepared = references.prepared }
        let action = try Payloads.send(chat: chat, text: StashText.wire(prepared.text, notes: notes), input: prepared.native + attachments.items.map(\.input), activeTurn: timeline.activeTurn, steer: steer, settings: sendSettings, clientID: UUID().uuidString)
        guard supports(action.params["method"].string) else { throw PocketError.unavailable("电脑端暂不支持这次发送方式。") }
        if referenceContext != nil { try await persistDrafts() } else { await saveDrafts() }
        guard selection == ticket, self.selected?.id == chat.id, computer?.id == chat.key.computer else { throw PocketError.staleConnection }
        let reply = try await mutate(action, scope: chat.id, draft: text, draftRevision: sentRevision, attachmentIDs: Set(attachments.items.map(\.id)), referenceContext: referenceContext)
        if self.selected?.id == chat.id {
            if settings == sendSettings { pendingSettings = false }
            if draft == text, draftRevision == sentRevision { updateDraft("") }
            let turn = reply["turn"]["id"].optionalString ?? reply["turnId"].optionalString
            if steer, selection == ticket, generation == link, let turn {
                timeline.recordConfirmedSteer(expectedTurn: action.params["params"]["expectedTurnId"].string, returnedTurn: turn)
            }
            if let turn, !timeline.completedTurns.contains(turn), timeline.activeTurn == nil { timeline.activeTurn = turn }
            if let task, let turn { try? await linkFollow(task.id, thread: chat.key, turn: turn) }
            await saveDrafts(); try await loadHistory(); try await loadQueue()
        }
    }
    /// The composer's send: the linked task's next turn when one is chosen, otherwise an ordinary message.
    func sendTask() async throws {
        guard let task = taskNext else { try await send(); return }
        taskNext = nil
        try await continueTask(task)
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
        let ticket = selection, link = generation
        let chat = try await requireAccess(selected)
        guard selection == ticket, generation == link, self.selected?.id == chat.id else { throw PocketError.staleConnection }
        let reply = try await mutate(Payloads.native(runtime: chat.runtimeID, method: "turn/steer", params: ["threadId": .string(chat.key.thread), "expectedTurnId": .string(turn), "clientUserMessageId": .string(UUID().uuidString), "input": entry["input"]]), scope: chat.id)
        guard selection == ticket, generation == link, self.selected?.id == chat.id else { throw PocketError.staleConnection }
        timeline.recordConfirmedSteer(expectedTurn: turn, returnedTurn: reply["turn"]["id"].optionalString ?? reply["turnId"].string)
        try await queueAction("thread/queue/delete", id: id)
    }
    func moveQueued(_ id: String, delta: Int) async throws {
        guard let selected, let index = queue.firstIndex(where: { $0["id"].string == id }), queue.indices.contains(index + delta) else { return }
        let chat = try await requireAccess(selected)
        var ordered = queue; ordered.swapAt(index, index + delta)
        _ = try await mutate(Payloads.native(runtime: chat.runtimeID, method: "thread/queue/reorder", params: ["threadId": .string(chat.key.thread), "queuedSubmissionIds": .array(ordered.map { $0["id"] })]), scope: chat.id)
        try await loadQueue()
    }
    /// The goal the conversation works towards: set, paused or resumed from this phone, or cleared.
    func setGoal(objective: String?, paused: Bool = false) async throws {
        guard let chat = selected else { return }
        let owned = try await requireAccess(chat)
        let request = ConversationGoal.request(objective: objective, paused: paused)
        _ = try await mutate(Payloads.native(runtime: owned.runtimeID, method: request.method, params: request.params.merging(["threadId": .string(chat.key.thread)])), scope: chat.id)
        try? await loadGoal()
    }
    func loadGoal() async throws {
        guard let chat = selected, supports("thread/goal/get", runtime: runtimes.first { $0.id == chat.runtimeID }) else { return }
        let ticket = selection
        let result = try await native("thread/goal/get", ["threadId": .string(chat.key.thread)], runtime: chat.runtimeID)
        guard ticket == selection else { return }
        goal = result["goal"].object.isEmpty ? nil : result["goal"]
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
        let input: JSON
        if ["txt", "md", "swift", "rs", "kt", "json", "log", "csv", "patch", "diff"].contains(ext), let text = String(data: data, encoding: .utf8) {
            input = ["type": "text", "text": .string("附件：\(url.lastPathComponent)\n\n\(text)")]
        } else {
            let mime: String
            switch ext { case "png": mime = "image/png"; case "jpg", "jpeg": mime = "image/jpeg"; case "webp": mime = "image/webp"; case "gif": mime = "image/gif"; default: throw PocketError.unavailable("对话可附加图片和文本文件，其他文档可先存到灵感。") }
            let result = try await mutate(WireAction("attachment/upload", ["name": .string(url.lastPathComponent), "mime": .string(mime), "base64": .string(data.base64EncodedString())]), scope: "upload:" + UUID().uuidString)
            guard !result["attachmentId"].string.isEmpty else { throw PocketError.protocolFailure("attachment_id") }
            input = ["type": "pocketImage", "attachmentId": result["attachmentId"]]
        }
        try await keepAttachment(DraftAttachment(input: input, name: url.lastPathComponent), scope: chat.id)
    }
    func prepareEdit(_ item: TimelineItem) async throws {
        guard edit == nil else { throw PocketError.unavailable("请先完成或取消当前编辑。") }
        guard let selected else { return }; let chat = try await requireAccess(selected)
        guard timeline.activeTurn == nil, item.kind == "userMessage" else { throw PocketError.unavailable("请等本轮结束后再编辑。") }
        let reply = try await read("thread/edit/prepare", ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread), "turnId": .string(item.turnID), "itemId": .string(item.itemID)])
        guard self.selected?.id == chat.id, reply["threadId"].string == chat.key.thread, reply["turnId"].string == item.turnID, reply["itemId"].string == item.itemID, reply["allowed"].bool, !reply["editToken"].string.isEmpty else { throw PocketError.unavailable("这条消息目前不能编辑。") }
        edit = MessageEdit(item: item, text: reply["text"].string, preparation: reply, scope: chat.id, runtimeID: chat.runtimeID)
        try await persistEdit()
    }
    func persistEdit() async throws {
        guard let edit, let store else { return }
        let value = editRecord(edit)
        try await store.saveEdit(value, scope: edit.scope)
    }
    func editRecord(_ edit: MessageEdit) -> JSON {
        ["item": edit.item.raw, "turnId": .string(edit.item.turnID), "text": .string(edit.text), "preparation": edit.preparation, "reverted": .bool(edit.reverted),
         "runtimeId": .string(edit.runtimeID), "threadId": edit.preparation["threadId"], "phase": .string(edit.phase.rawValue),
         "revertCommandId": edit.revertCommandID.map(JSON.string) ?? .null, "sendCommandId": edit.sendCommandID.map(JSON.string) ?? .null]
    }
    func reconcileEdit() async throws {
        guard !reconcilingEdit, !busy.contains("edit-send"), let saved = edit, let chat = selected, saved.scope == chat.id,
              let transport = connection, let store, supports("thread/edit/status") else { return }
        reconcilingEdit = true; defer { reconcilingEdit = false }
        let ticket = selection, link = generation, token = saved.preparation["editToken"]
        let commands = try await store.outbox(computer: chat.key.computer)
        let resolution = try await EditRecovery.read(transport: transport, record: editRecord(saved), commands: commands)
        guard !busy.contains("edit-send"), selection == ticket, generation == link, connection === transport,
              var current = edit, current.scope == chat.id, current.preparation["editToken"] == token else { throw PocketError.staleConnection }
        for id in resolution.acceptedCommands { try await store.settle(id, state: .accepted) }
        guard !busy.contains("edit-send"), selection == ticket, generation == link, connection === transport,
              let latest = edit, latest.preparation["editToken"] == token else { throw PocketError.staleConnection }
        current = latest
        if resolution.finished {
            try await store.finishEdit(scope: chat.id, token: token.string)
            if edit?.preparation["editToken"] == token { edit = nil }
        } else {
            current.phase = resolution.phase
            current.requiresStatus = false
            if resolution.phase == .reverted { current.reverted = true }
            current.preparation["version"] = resolution.version
            edit = current; try await persistEdit()
        }
        try await refreshOutbox()
    }
    func cancelEdit() async throws {
        guard let edit, !busy.contains("edit-send"), !outbox.contains(where: { $0.scope == edit.scope && $0.state.unresolved }) else { throw PocketError.unavailable("正在等待这次编辑的结果。") }
        if let store { try await store.finishEdit(scope: edit.scope, token: edit.preparation["editToken"].string) }; self.edit = nil
    }
    func submitEdit() async throws {
        guard let selected, var edit, edit.scope == selected.id else { return }
        guard edit.canSubmit else { throw PocketError.unavailable(edit.phase == .expired ? "原编辑凭据已过期，编辑稿已保留，请在电脑上确认后重新编辑。" : "这次编辑还在确认结果，请稍后再试。") }
        let ticket = selection, token = edit.preparation["editToken"]
        let chat = try await requireAccess(selected)
        guard selection == ticket, let current = self.edit, current.preparation["editToken"] == token, edit.runtimeID == chat.runtimeID else { throw PocketError.staleConnection }
        edit = current
        guard timeline.activeTurn == nil else { throw PocketError.unavailable("请等本轮结束后再编辑。") }
        try await persistEdit()
        if !edit.reverted {
            let commandID = UUID().uuidString
            edit.revertCommandID = commandID; edit.phase = .reverting; self.edit = edit; try await persistEdit()
            let reply: JSON
            do {
                reply = try await mutate(WireAction("thread/edit/revert", ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread), "turnId": .string(edit.item.turnID), "itemId": .string(edit.item.itemID), "version": edit.preparation["version"], "editToken": token]), scope: chat.id, id: commandID)
            } catch {
                if self.edit?.preparation["editToken"] == token { self.edit?.phase = error is DefiniteRejection ? .prepared : .unknownRevert; try await persistEdit() }
                throw error
            }
            guard reply["status"].string == "reverted", reply["threadId"].string == chat.key.thread else { throw PocketError.protocolFailure("edit_revert") }
            guard selection == ticket, self.edit?.preparation["editToken"] == token else { throw PocketError.staleConnection }
            edit = self.edit!
            edit.reverted = true; edit.phase = .reverted; edit.preparation["version"] = reply["version"]; self.edit = edit; try await persistEdit()
            liveTurns = []
        }
        guard selection == ticket, let readyEdit = self.edit, readyEdit.preparation["editToken"] == token else { throw PocketError.staleConnection }
        edit = readyEdit
        let inner: JSON = ["threadId": .string(chat.key.thread), "clientUserMessageId": .string(UUID().uuidString), "input": [["type": "text", "text": .string(StashText.wire(edit.text, notes: notes))]]]
        let params: JSON = ["runtimeId": .string(chat.runtimeID), "method": "turn/start", "preparedInput": edit.preparation["editToken"], "params": inner.merging(settings.fields)]
        let commandID = UUID().uuidString
        edit.sendCommandID = commandID; edit.phase = .sending; self.edit = edit; try await persistEdit()
        do { _ = try await mutate(WireAction("codex/request", params), scope: chat.id, id: commandID) }
        catch {
            if self.edit?.preparation["editToken"] == token { self.edit?.phase = error is DefiniteRejection ? .reverted : .unknownSend; try await persistEdit() }
            throw error
        }
        try await store?.finishEdit(scope: chat.id, token: token.string)
        if selection == ticket, self.edit?.preparation["editToken"] == token { self.edit = nil; try await loadHistory() }
    }
    func media(_ media: JSON, in item: TimelineItem, chat child: Chat? = nil) async throws -> Data {
        let transport = connection
        var reader: (any PocketTransport)? = transport
        #if DEBUG
        if let galleryFixture { reader = galleryFixture }
        #endif
        guard let chat = child ?? selected, let reader, computer?.id == chat.key.computer else { throw PocketError.staleConnection }
        let ticket = selection, link = generation
        let paged = runtimes.first { $0.id == chat.runtimeID }?.supports("thread/turns/list") == true
        let bytes = try await HistoryMedia.read(media, in: item, chat: chat, transport: reader, nativePaging: paged)
        guard ticket == selection, generation == link, connection === transport, computer?.id == chat.key.computer else { throw PocketError.staleConnection }
        return bytes
    }
}
