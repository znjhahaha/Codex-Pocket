import Foundation

public struct CommandReceipt: Sendable {
    public var terminalState: DeliveryState?
    public var raw: JSON
}

public enum CommandRecovery {
    public static func read(transport: any PocketTransport, commandID: String) async throws -> CommandReceipt {
        // This is a read selector, not a replay of the original mutation's command ID.
        let raw = try await transport.request(method: "commands/status", params: ["commandId": .string(commandID)], commandID: nil, timeout: 15_000)
        let state: DeliveryState?
        switch raw["status"].string {
        case "accepted": state = .accepted
        case "rejected": state = .rejected
        default: state = nil
        }
        return CommandReceipt(terminalState: state, raw: raw)
    }
}
