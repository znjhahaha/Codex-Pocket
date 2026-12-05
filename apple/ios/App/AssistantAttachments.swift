import Foundation
import PocketCore

extension PocketModel {
    func addAssistantAttachment(url: URL, scope: String) async throws -> AttachmentDraft {
        guard let store, let owner = computer?.id else { throw PocketError.storage("unavailable") }
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        let current = try await store.readAttachmentDraft(scope: scope)
        let journal = try await store.outbox(computer: owner)
        let transferred = journal.filter { $0.scope == scope && ($0.state == .waiting || $0.state.unresolved || $0.state == .accepted) }.reduce(into: Set<String>()) { $0.formUnion($1.attachmentIDs ?? []) }
        guard current.items.filter({ !transferred.contains($0.id) }).count < 4 else { throw PocketError.unavailable("每条消息最多 4 个附件") }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        let data = try handle.read(upToCount: 8 * 1024 * 1024 + 1) ?? Data()
        let item = try AssistantAttachments.captured(data, name: url.lastPathComponent)
        let target = try await AssistantAttachments.file(root: store.root, id: item.id)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        guard computer?.id == owner else { throw PocketError.staleConnection }
        return try await store.insertAttachment(item, scope: scope)
    }

    /// Called before claiming the message. Upload outcomes are journaled independently;
    /// an uncertain upload is reconciled by command id and is never repeated.
    func prepareAssistantSend(_ entry: OutboxEntry) async throws -> JSON {
        guard entry.method == "assistant/send", entry.state == .waiting else { return entry.params }
        guard let store, computer?.id == entry.computer else { throw PocketError.staleConnection }
        if let prepared = try await store.get(JSON.self, bucket: "assistantWire", key: entry.id) { return prepared }
        let context = try assistantContext()
        let draft = try await store.readAttachmentDraft(scope: entry.scope)
        let requested = entry.attachmentIDs ?? []
        // Retained per-message items survive draft removal and cancelled/rejected sends.
        let retained = try await store.get([DraftAttachment].self, bucket: "assistantFiles", key: entry.id) ?? draft.items.filter { requested.contains($0.id) }
        guard requested == Set(retained.map(\.id)) else { throw PocketError.storage("assistant_attachment_missing") }
        try AssistantAttachments.validate(retained)
        var inputs: [JSON] = []
        for item in retained {
            try checkAssistantContext(context)
            let url = try await AssistantAttachments.file(root: store.root, id: item.id)
            let data = try Data(contentsOf: url)
            if item.input["mime"].string == "text/plain" {
                inputs.append(["type": "textFile", "id": .string(item.id), "name": .string(item.name), "text": .string(try AssistantAttachments.text(data))])
            } else {
                _ = try AssistantAttachments.captured(data, name: item.name, id: item.id)
                let uploadScope = "assistant-upload:\(entry.computer):\(item.id)"
                let journal = try await store.outbox(computer: entry.computer)
                let previous = journal.last { $0.scope == uploadScope && $0.method == "attachment/upload" }
                let response: JSON
                if let previous, previous.state == .accepted, let result = previous.result { response = result }
                else if let previous, previous.state.unresolved || previous.state == .waiting { throw PocketError.uncertain(previous.id) }
                else {
                    response = try await mutateAssistant(WireAction("attachment/upload", ["name": .string(item.name), "mime": item.input["mime"], "base64": .string(data.base64EncodedString())]), scope: uploadScope, context: context)
                }
                try checkAssistantContext(context)
                guard UUID(uuidString: response["attachmentId"].string) != nil else { throw PocketError.protocolFailure("assistant_attachment_receipt") }
                inputs.append(["type": "pocketImage", "attachmentId": response["attachmentId"], "name": .string(item.name)])
            }
        }
        try checkAssistantContext(context)
        var params = entry.params
        if !inputs.isEmpty { params["attachments"] = .array(inputs) }
        try await store.put(params, bucket: "assistantWire", key: entry.id)
        try checkAssistantContext(context)
        return params
    }
    func retainAssistantAttachments(_ items: [DraftAttachment], entry: OutboxEntry) async throws {
        try AssistantAttachments.validate(items)
        try await store?.put(items, bucket: "assistantFiles", key: entry.id)
    }
    func restoreAssistantAttachments(_ entry: OutboxEntry) async throws {
        guard entry.state == .cancelled || entry.state == .rejected, let store else { return }
        let retained = try await store.get([DraftAttachment].self, bucket: "assistantFiles", key: entry.id) ?? []
        for item in retained { _ = try await store.insertAttachment(item, scope: entry.scope) }
    }
}
