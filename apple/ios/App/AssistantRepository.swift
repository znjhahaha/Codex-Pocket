import Foundation
import PocketCore
import CryptoKit
import WidgetKit

extension PocketModel {
    func loadAssistant(older: Bool = false) async throws {
        guard !assistantLoading else { return }; assistantLoading = true; defer { assistantLoading = false }
        let conversation = assistant.selectedConversation
        var params: JSON = ["after": 0, "limit": 50, "models": true]
        if let conversation { params["conversationId"] = .string(conversation) }
        if older { guard !assistant.nextBefore.isNull else { return }; params["before"] = assistant.nextBefore }
        do {
            let raw = try await read("assistant/read", params, timeout: 8_000)
            guard assistant.selectedConversation == conversation else { return }
            assistant.read(raw, older: older); lastAssistantFailure = nil
            if let computer, let store { try await store.put(assistant, bucket: "assistant", key: computer.id) }
            if !older { try await resumeRecentHandoff() }
        } catch {
            lastAssistantFailure = lastAssistantFailure ?? Date()
            throw error
        }
    }
    func assistantAction(_ method: String, fields: [String: JSON] = [:], scope: String? = nil) async throws -> JSON {
        guard !assistant.runtime.isEmpty || method == "assistant/prepare" else { throw PocketError.unavailable("请先准备电脑上的助理。") }
        let reply = try await mutate(Payloads.assistant(method, runtime: assistant.runtime, fields: fields), scope: scope ?? "assistant-control:\(computer?.id ?? "")")
        try await loadAssistant(); return reply
    }
    func sendAssistant(workspace: Chat? = nil, task: String? = nil) async throws {
        guard canSendAssistant, let computer, let store else { throw PocketError.unavailable("先连接电脑，准备好助理后就可以交办事情。") }
        let originalDraft = assistantDraft
        let text = originalDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 65_536 else { throw PocketError.unavailable("请输入消息，最多 64 KiB。") }
        let scope = assistantScope
        var params: JSON = ["runtimeId": .string(assistant.runtime), "conversationId": .string(assistant.conversation), "message": .string(StashText.wire(text, notes: notes))]
        if let workspace { params = params.merging(["threadId": .string(workspace.key.thread), "sourceRuntimeId": .string(workspace.runtimeID), "sourceConfigStoreId": .string(workspace.key.store)]) }
        if let task { params["taskId"] = .string(task) }
        let revision = assistantDraftRevision
        let entry = OutboxEntry(computer: computer.id, scope: scope, action: WireAction("assistant/send", params), draft: originalDraft, draftRevision: revision)
        await saveDrafts(); try await store.enqueue(entry)
        try await store.consumeDraft(scope: scope, sent: originalDraft, revision: revision)
        if assistantScope == scope, assistantDraftRevision == revision, assistantDraft.trimmingCharacters(in: .whitespacesAndNewlines) == text { updateAssistantDraft("") }
        try await refreshOutbox()
        if online { try await drainAssistant() }
    }
    func drainAssistant() async throws {
        guard online, !draining, let store, let computer else { return }
        draining = true; defer { draining = false }
        for entry in try await store.outbox(computer: computer.id) where entry.state == .waiting && entry.method == "assistant/send" {
            let params = entry.params
            let snapshot = try await read("assistant/read", ["after": 0, "limit": 1, "conversationId": params["conversationId"]])
            var target = AssistantState(); target.read(snapshot)
            guard target.accepting, target.runtime == params["runtimeId"].string, target.conversation == params["conversationId"].string else { continue }
            if outbox.contains(where: { $0.scope == entry.scope && $0.state.unresolved }) { continue }
            _ = try await dispatch(entry.id)
        }
        try await refreshOutbox()
    }
    func chooseAssistantConversation(_ id: String) async throws {
        await saveDrafts(); assistant.selectedConversation = id; assistant.messages = []; assistant.streamText = ""; assistant.streamCursor = nil
        assistantDraft = try await store?.get(String.self, bucket: "draft", key: assistantScope) ?? ""
        assistantDraftRevision = try await store?.get(UInt64.self, bucket: "draftRevision", key: assistantScope) ?? 0
        try await loadAssistant()
    }
    func newAssistantConversation(folder: String? = nil) async throws {
        var fields: [String: JSON] = [:]; if let folder, !folder.isEmpty { fields["folder"] = .string(folder) }
        let value = try await assistantAction("assistant/v2/conversation/create", fields: fields)
        guard !value["conversation"]["id"].string.isEmpty else { throw PocketError.protocolFailure("assistant_conversation") }
        try await chooseAssistantConversation(value["conversation"]["id"].string)
    }
    func stopAssistant() async throws {
        let operation = assistant.raw["activeCoordinatorOperationId"].string
        guard !operation.isEmpty else { return }
        _ = try await assistantAction("assistant/v2/conversation/interrupt", fields: ["conversationId": .string(assistant.conversation), "operationId": .string(operation)], scope: "stop-assistant:\(operation)")
    }
    func respondAssistant(_ operation: JSON, response: JSON) async throws {
        guard assistant.questions.contains(where: { $0["id"] == operation["id"] && $0["question"]["request_id"] == operation["question"]["request_id"] }) else { throw PocketError.unavailable("这个问题已经结束。") }
        _ = try await assistantAction("assistant/respond", fields: ["operationId": operation["id"], "requestId": operation["question"]["request_id"], "response": response], scope: "assistant-response:\(operation["id"].string):\(operation["question"]["request_id"].string)")
    }
    func resumeRecentHandoff() async throws {
        // Only a confirmed, last retained message younger than one day may resume automatically.
        guard assistant.raw["fresh"] != false, !assistant.raw["paused"].bool else { return }
        let page = assistant.raw["conversationPage"].isNull ? assistant.raw : assistant.raw["conversationPage"]
        for operation in assistant.operations {
            guard Admission.resumeHandoff(operation, lastMessage: page["messages"].array.last, now: Int64(Date().timeIntervalSince1970 * 1000)),
                  !resumedHandoffs.contains(operation["id"].string) else { continue }
            resumedHandoffs.insert(operation["id"].string)
            _ = try await mutate(Payloads.assistant("assistant/resume", runtime: assistant.runtime, fields: ["operationId": operation["id"]]), scope: "assistant-handoff:\(operation["id"].string)")
        }
    }
    func downloadArtifact(_ artifact: JSON) async throws -> URL {
        guard artifact["availability"].string == "available", artifact["kind"].string == "file", !artifact["version"].string.isEmpty,
              artifact["sha256"].string.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
              (0...24 * 1024 * 1024).contains(artifact["sizeBytes"].int) else { throw PocketError.unavailable("这份文件暂不可下载。") }
        let ticket = generation; var data = Data(), eof = false
        while !eof {
            let chunk = try await read("assistant/artifact/read", ["artifactId": artifact["id"], "offset": .integer(Int64(data.count))])
            guard ticket == generation, chunk["artifactId"] == artifact["id"], chunk["version"] == artifact["version"], chunk["sha256"] == artifact["sha256"], chunk["sizeBytes"] == artifact["sizeBytes"], chunk["offset"].int == data.count,
                  let bytes = Data(base64Encoded: chunk["data"].string), bytes.count <= 196608, data.count + bytes.count <= artifact["sizeBytes"].int else { throw PocketError.protocolFailure("artifact_chunk") }
            eof = chunk["eof"].bool
            guard eof == (data.count + bytes.count == artifact["sizeBytes"].int), !bytes.isEmpty || eof else { throw PocketError.protocolFailure("artifact_progress") }
            data.append(bytes)
        }
        // The broker promises an immutable signed-by-digest artifact version; validate that transfer contract.
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == artifact["sha256"].string else { throw PocketError.protocolFailure("artifact_digest") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = URL(fileURLWithPath: artifact["name"].optionalString ?? "artifact").lastPathComponent
        let url = directory.appendingPathComponent(name); try data.write(to: url, options: .atomic); return url
    }
    func saveNote(_ note: StashNote) async throws {
        guard let store else { throw PocketError.storage("unavailable") }
        try await store.saveNote(note); notes = try await store.notes()
        WidgetCenter.shared.reloadAllTimelines(); await ReminderService.sync(notes: notes)
    }
    @discardableResult func createNote(_ text: String, todo: Bool = false) async throws -> StashNote {
        guard let store else { throw PocketError.storage("unavailable") }
        let note = try await store.createNote(body: StashText.quick(text, todo: todo))
        notes = try await store.notes(); WidgetCenter.shared.reloadAllTimelines(); return note
    }
    func deleteNote(_ id: Int) async throws {
        guard let store else { throw PocketError.storage("unavailable") }
        try await store.deleteNote(id); notes = try await store.notes(); WidgetCenter.shared.reloadAllTimelines(); await ReminderService.sync(notes: notes)
    }
    func attachToNote(_ id: Int, url: URL) async throws {
        guard let store, var note = notes.first(where: { $0.id == id }) else { return }
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let image = ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains(url.pathExtension.lowercased())
        let marker = try await store.addAttachment(noteID: id, name: url.lastPathComponent, data: data, isImage: image)
        note.body += (note.body.isEmpty ? "" : "\n\n") + marker + "\n"; note.updated = Date(); try await saveNote(note)
    }
}
