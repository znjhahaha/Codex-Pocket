import Foundation

/// A permission read belongs to one selection and connection, even when a thread is reopened.
public struct ConversationPermissionContext: Hashable, Sendable {
    public let key: ThreadKey
    public let runtime: String
    public let generation: UInt64
    public let selection: UInt64
    public init(chat: Chat, generation: UInt64, selection: UInt64) {
        key = chat.key; runtime = chat.runtimeID; self.generation = generation; self.selection = selection
    }
    public func matches(computer: String?, chat: Chat?, generation: UInt64, selection: UInt64) -> Bool {
        computer == key.computer && chat?.key == key && chat?.runtimeID == runtime && self.generation == generation && self.selection == selection
    }
    public var readAction: WireAction { WireAction("thread/permissions/read", ["runtimeId": .string(runtime), "threadId": .string(key.thread)]) }
}

public struct ConversationPermissionPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let description: String
    public let enabled: Bool
    public let reason: String?
}

/// Only advertised IDs cross the wire. Native policies and named-profile configuration stay on the computer.
public struct ConversationPermissions: Equatable, Sendable {
    public let context: ConversationPermissionContext
    public let status: String
    public let revision: String?
    public let currentPresetID: String?
    public let currentLabel: String?
    public let presets: [ConversationPermissionPreset]
    public let pending: Bool
    public let reason: String?

    public init(_ reply: JSON, context: ConversationPermissionContext) throws {
        guard reply["runtimeId"].string == context.runtime, reply["threadId"].string == context.key.thread,
              reply["computerId"].isNull || reply["computerId"].string == context.key.computer,
              reply["configStoreId"].isNull || reply["configStoreId"].string == context.key.store else { throw PocketError.staleConnection }
        self.context = context
        let knownStatuses = ["ready", "saved", "unknown", "unsupported", "error", "initializing", "update_required"]
        let state = knownStatuses.contains(reply["status"].string) ? reply["status"].string : "unknown"
        status = reply["error"].isNull ? state : "error"
        revision = status == "saved" ? nil : Self.opaque(reply["revision"], limit: 1024)
        currentPresetID = Self.opaque(reply["currentPresetId"], limit: 512)
        currentLabel = Self.text(reply["currentLabel"], limit: 160)
        pending = !reply["pending"].isNull && reply["pending"] != false
        reason = status == "error" ? nil : Self.text(reply["reason"], limit: 600)
        let rows = reply["presets"].array
        let ids = rows.compactMap { Self.opaque($0["id"], limit: 512) }
        let counts = Dictionary(grouping: ids, by: { $0 }).mapValues(\.count)
        presets = rows.compactMap { row in
            guard let id = Self.opaque(row["id"], limit: 512), counts[id] == 1,
                  let label = Self.text(row["label"], limit: 160) else { return nil }
            return ConversationPermissionPreset(id: id, label: label, description: Self.text(row["description"], limit: 600) ?? "",
                                                enabled: state != "saved" && row["enabled"] == true, reason: Self.text(row["reason"], limit: 600))
        }
    }
    public static func saved(_ reply: JSON, context: ConversationPermissionContext) throws -> Self {
        guard reply["computerId"].string == context.key.computer, reply["configStoreId"].string == context.key.store,
              reply["threadId"].string == context.key.thread else { throw PocketError.staleConnection }
        var value = reply["savedPermissions"]
        // Persisted settings never provide live authority, even if an older producer says ready.
        value["status"] = value["status"] == "unknown" ? "unknown" : "saved"; value["revision"] = .null
        value["presets"] = .array(value["presets"].array.map { $0.merging(["enabled": false]) })
        return try Self(value, context: context)
    }
    public var writable: Bool { status == "ready" && revision != nil && !pending }
    public var label: String {
        if let preset = presets.first(where: { $0.id == currentPresetID }) { return preset.label }
        if currentPresetID == nil || currentPresetID == "custom" {
            if status == "saved", let currentLabel { return currentLabel }
            if status == "ready", revision != nil { return currentLabel ?? "自定义权限" }
        }
        return status == "saved" ? "会话已保存的权限" : "尚未读取当前权限"
    }
    public var notice: String? {
        if pending { return "正在等待电脑确认权限更改。" }
        switch status {
        case "initializing": return "正在读取原生权限能力。"
        case "update_required": return "请在电脑上更新桥接服务并重启 Codex，然后重新读取。"
        case "unsupported": return reason ?? "当前运行端不支持会话权限选择。"
        case "saved": return "这是会话已保存的权限；请在电脑上打开这段会话后再修改。"
        case "error": return "读取会话权限失败，请重新读取。"
        case "ready":
            if revision == nil { return "需要重新读取当前权限。" }
            return presets.isEmpty ? "当前运行端未提供可选权限。" : nil
        default: return reason ?? "当前权限尚未确认，请在电脑上打开这段会话后重新读取。"
        }
    }
    public func updateAction(presetID: String, confirmedFullAccess: Bool) throws -> WireAction {
        guard writable, let revision, let preset = presets.first(where: { $0.id == presetID }), preset.enabled else {
            throw PocketError.unavailable("这项权限当前不可选择，请重新读取。")
        }
        guard presetID != "full" || confirmedFullAccess else { throw PocketError.unavailable("请先确认是否授予完全访问权限。") }
        return WireAction("thread/permissions/update", ["runtimeId": .string(context.runtime), "threadId": .string(context.key.thread),
                                                       "presetId": .string(presetID), "expectedRevision": .string(revision)])
    }
    public func adopting(_ reply: JSON, requested: String) throws -> Self {
        let next = try Self(reply, context: context)
        guard next.writable, next.currentPresetID == requested else {
            throw PocketError.unavailable("电脑上的权限与这次选择不同，请重新读取。")
        }
        return next
    }
    private static func opaque(_ value: JSON, limit: Int) -> String? {
        guard case .string(let text) = value, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.count <= limit, !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return text
    }
    private static func text(_ value: JSON, limit: Int) -> String? {
        guard case .string(let text) = value else { return nil }
        let safe = String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit).map { CharacterSet.controlCharacters.contains($0) ? UnicodeScalar(32)! : $0 }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return safe.isEmpty ? nil : safe
    }
}

/// The shared journal provides atomic claims. The caller fences the selected owner after every suspension.
public enum ConversationPermissionMutation {
    @MainActor public static func perform(
        snapshot: ConversationPermissions, presetID: String, confirmedFullAccess: Bool, store: PocketStore,
        validate: @MainActor () throws -> Void,
        write: @MainActor (WireAction, String) async throws -> JSON,
        read: @MainActor (WireAction) async throws -> JSON
    ) async throws -> ConversationPermissions {
        try validate()
        let action = try snapshot.updateAction(presetID: presetID, confirmedFullAccess: confirmedFullAccess)
        let context = snapshot.context
        let pending = try await store.outbox(computer: context.key.computer)
        try validate()
        if let blocker = pending.first(where: { $0.state.unresolved && ($0.scope == context.key.encoded || $0.scope == "global") }) {
            throw PocketError.uncertain(blocker.id)
        }
        let entry = OutboxEntry(computer: context.key.computer, scope: context.key.encoded, action: action)
        try await store.enqueue(entry)
        do { try validate() }
        catch { try await store.cancelWaiting(entry.id); throw error }
        guard try await store.claim(entry.id) != nil else {
            try await store.cancelWaiting(entry.id)
            throw PocketError.unavailable("正在等待上一项操作的结果。")
        }
        do { try validate() }
        catch {
            // Claimed, but no request has been issued. It must not be recovered as a write.
            try await store.settle(entry.id, state: .rejected); throw error
        }
        let ack: JSON
        do {
            ack = try await write(action, entry.id)
            try validate()
            _ = try snapshot.adopting(ack, requested: presetID)
        } catch let refusal as any WireRejection {
            try await store.settle(entry.id, state: .rejected); throw refusal
        } catch {
            try await store.settle(entry.id, state: .unknown); throw PocketError.uncertain(entry.id)
        }
        try await store.settle(entry.id, state: .accepted, result: ack)
        try validate()
        let current = try await read(context.readAction)
        try validate()
        return try snapshot.adopting(current, requested: presetID)
    }
}
