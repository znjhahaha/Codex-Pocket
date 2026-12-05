import Foundation

public enum SessionMode: String, CaseIterable, Hashable, Sendable {
    case desktop, cli
    public var label: String { self == .desktop ? "跟随桌面" : "独立 CLI" }
    /// ProjectCreation.kt initialCreationMode: prefer the saved mode when ready;
    /// an already available mode precedes preparing a new runtime.
    public static func initial(preferred: Self, capabilities: Set<String>, runtimes: [Runtime]) -> Self {
        let modes: [Self] = capabilities.contains("runtime.desktop.unavailable") ? [.cli] : [.desktop, .cli]
        let ready = modes.filter { mode in
            runtimes.contains {
                $0.online && $0.role != "managedHost" && $0.source == mode.rawValue &&
                    (capabilities.contains("thread/start") || $0.supports("thread/start")) &&
                    (mode != .cli || $0.raw["readiness"]["stage"].isNull || $0.raw["readiness"]["stage"].string == "ready")
            }
        }
        if ready.contains(preferred) { return preferred }
        if let first = ready.first { return first }
        let preparable = modes.filter { capabilities.contains("runtime/ensure") && ($0 == .desktop || capabilities.contains("runtime.ensure.cli")) }
        if preparable.contains(preferred) { return preferred }
        return preparable.first ?? (modes.contains(preferred) ? preferred : modes[0])
    }
}

/// Broker session_access.rs: a revision is required; a partial snapshot cannot authorize a write.
public struct SessionPreferences: Equatable, Sendable {
    public let mode: SessionMode
    public let revision: UInt64
    public init(_ raw: JSON) throws {
        guard let mode = SessionMode(rawValue: raw["defaultMode"].string) else {
            throw PocketError.unavailable("电脑返回的状态不完整，请刷新后重试")
        }
        switch raw["revision"] {
        case .integer(let value) where value >= 0: revision = UInt64(value)
        case .unsigned(let value): revision = value
        default: throw PocketError.unavailable("电脑返回的状态不完整，请刷新后重试")
        }
        self.mode = mode
    }
    public func update(_ mode: SessionMode) -> WireAction {
        WireAction("session/preferences/update", ["mode": .string(mode.rawValue), "knownRevision": .unsigned(revision)])
    }
}

/// Keep the entire authenticated upstream snapshot, including fields added by newer helpers.
public struct UpstreamVersionObservation: Codable, Equatable, Sendable {
    public let versions: JSON
    public let observedAt: Date
    public init(diagnostics: JSON, observedAt: Date = Date()) {
        versions = diagnostics["upstreamVersions"]; self.observedAt = observedAt
    }
    public func version(_ key: String) -> String {
        let value = versions[key]
        return (value["version"].optionalString ?? "未知") +
            (value["generation"].optionalString.map { " · " + $0.prefix(10) } ?? "")
    }
}

public enum SettingsPendingOperations {
    public static func entries(_ outbox: [OutboxEntry], computer: String?) -> [OutboxEntry] {
        outbox.filter { $0.computer == computer && $0.state.unresolved }
            .sorted { $0.created > $1.created }
    }
    public static func label(_ entry: OutboxEntry, status: String? = nil) -> String {
        let method = entry.method == "codex/request" ? entry.params["method"].string : entry.method
        let action: String
        switch method {
        case "thread/start": action = "新建对话"
        case "thread/resume": action = "在电脑上继续"
        case "thread/name/set": action = "重命名"
        case "thread/archive": action = "归档"
        case "thread/unarchive": action = "取消归档"
        case "turn/start": action = "发送消息"
        case "turn/steer": action = "调整当前任务"
        case "turn/interrupt": action = "停止本轮任务"
        case "approvals/respond": action = "待处理请求"
        case "attachment/upload": action = "添加图片"
        case "devices/revoke": action = "撤销授权"
        default: action = method
        }
        let state: String
        switch status ?? entry.state.rawValue {
        case "submitted": state = "已提交"
        case "not_found": state = "未找到记录"
        default: state = "结果待确认"
        }
        return action + " · " + state
    }

    /// A status query never submits the original action, including a not_found receipt.
    @MainActor public static func inspect(_ entries: [OutboxEntry], computer: String, transport: any PocketTransport,
        validate: () throws -> Void, settle: (OutboxEntry, CommandReceipt) async throws -> Void) async throws -> [String: String] {
        var statuses: [String: String] = [:]
        for entry in Self.entries(entries, computer: computer) {
            try validate()
            let receipt: CommandReceipt
            do { receipt = try await CommandRecovery.read(transport: transport, commandID: entry.id) }
            catch let error as any WireRejection where ["not_found", "unknown", "remote_error"].contains(error.code) {
                try validate(); statuses[entry.id] = error.code; continue
            }
            try validate()
            statuses[entry.id] = receipt.raw["status"].string
            if receipt.terminalState != nil { try await settle(entry, receipt) }
        }
        return statuses
    }
}
