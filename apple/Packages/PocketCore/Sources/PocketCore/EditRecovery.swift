import Foundation

public enum EditPhase: String, Codable, Sendable { case prepared, reverting, reverted, sending, unknownRevert, unknownSend, expired }
public struct EditResolution: Sendable {
    public var phase: EditPhase
    public var finished: Bool
    public var version: JSON
    public var acceptedCommands: [String]
}
public enum EditRecovery {
    public static func read(transport: any PocketTransport, record: JSON, commands: [OutboxEntry]) async throws -> EditResolution {
        let result = try await transport.request(method: "thread/edit/status", params: ["runtimeId": record["runtimeId"], "threadId": record["threadId"], "editToken": record["preparation"]["editToken"]], commandID: nil, timeout: 15_000)
        return try resolve(record: record, commands: commands, status: result)
    }
    public static func resolve(record: JSON, commands: [OutboxEntry], status: JSON) throws -> EditResolution {
        let token = record["preparation"]["editToken"]
        guard !token.string.isEmpty, status["editToken"] == token, status["runtimeId"] == record["runtimeId"], status["threadId"] == record["threadId"] else { throw PocketError.protocolFailure("edit_status_identity") }
        let related = commands.filter { $0.params["runtimeId"] == record["runtimeId"] }
        let revert = related.filter { $0.method == "thread/edit/revert" && $0.params["threadId"] == record["threadId"] && $0.params["editToken"] == token }
        let sends = related.filter { $0.method == "codex/request" && $0.params["method"].string == "turn/start" && $0.params["params"]["threadId"] == record["threadId"] && $0.params["preparedInput"] == token }
        let sent = sends.contains { $0.state == .accepted }
        let unknownSend = sends.contains { $0.state.unresolved } || (sends.isEmpty && record["phase"].string == EditPhase.unknownSend.rawValue)
        let version = status["version"].isNull ? record["preparation"]["version"] : status["version"]
        if sent || status["status"].string == "sent" {
            return EditResolution(phase: .reverted, finished: true, version: version, acceptedCommands: (revert + sends).filter { $0.state.unresolved }.map(\.id))
        }
        switch status["status"].string {
        case "reverted": return EditResolution(phase: unknownSend ? .unknownSend : .reverted, finished: false, version: version, acceptedCommands: revert.filter { $0.state.unresolved }.map(\.id))
        case "prepared": return EditResolution(phase: unknownSend ? .unknownSend : revert.contains(where: { $0.state.unresolved }) ? .unknownRevert : .prepared, finished: false, version: version, acceptedCommands: [])
        case "expired": return EditResolution(phase: .expired, finished: false, version: version, acceptedCommands: [])
        default: return EditResolution(phase: unknownSend ? .unknownSend : .unknownRevert, finished: false, version: version, acceptedCommands: [])
        }
    }
}
