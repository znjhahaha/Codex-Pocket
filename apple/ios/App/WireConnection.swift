import Foundation
import PocketCore
import PocketWire

/// The generated synchronous client is thread safe. Polling and requests use separate detached tasks.
final class WireConnection: PocketTransport, @unchecked Sendable {
    private let client = PocketClient()
    private let activity = TransportActivity()
    static func directFallback(for error: Error) -> String? {
        if error is CancellationError || error as? PocketError == .staleConnection { return nil }
        if let wire = error as? PocketWireError, case .Transport(let code) = wire, code == "p2p_timeout" { return "direct_timeout" }
        return "direct_unavailable"
    }
    static func message(for error: Error) -> String? {
        guard let error = error as? PocketWireError else { return nil }
        switch error {
        case .Transport(let code):
            switch code {
            case "relay_tls", "tls_configuration": return "无法验证连接线路的安全证书，请检查设备时间和连接设置。"
            case "tls_handshake": return "与电脑建立加密连接失败，请检查连接线路后重试。"
            case "relay_unauthorized": return "连接线路没有接受此配对码，请在电脑上生成新的配对码。"
            case "timeout": return "连接超时，请确认电脑上的 Pocket 和连接线路正在运行。"
            case "relay_unavailable": return "公网连接线路暂时不可用，请检查电脑上的连接设置。"
            default: return "暂时连不上电脑，请确认电脑上的 Pocket 正在运行。"
            }
        default: return nil
        }
    }
    func connect(config: JSON) async throws {
        let encoded = try config.encoded(), client = client
        try await Task.detached(priority: .userInitiated) { try client.connect(configJson: encoded) }.value
    }
    func request(method: String, params: JSON, commandID: String?, timeout: UInt32 = 15_000) async throws -> JSON {
        try activity.begin(); defer { activity.end() }
        let encoded = try params.encoded(), client = client
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try client.request(method: method, paramsJson: encoded, commandId: commandID, timeoutMs: timeout)
            }.value
            return try JSON(text: result)
        } catch let error as PocketWireError {
            switch error {
            case .Uncertain(let commandId): throw PocketError.uncertain(commandId)
            case .Rejected(let code): throw DefiniteRejection(code: code)
            case .InvalidInput(let code): throw DefiniteRejection(code: code)
            default: throw error
            }
        }
    }
    func nextEvent() async throws -> JSON? {
        let client = client
        let result = try await Task.detached(priority: .utility) { try client.nextEvent(timeoutMs: 1000) }.value
        return try result.map { try JSON(text: $0) }
    }
    func disconnect() async { let client = client; await Task.detached { client.disconnect() }.value }
    func retire() async {
        await activity.drain()
        await disconnect()
    }
    func routeKind() async -> String? { let client = client; return await Task.detached { client.activeRouteKind() }.value }
    func availableP2P() async -> Bool { let client = client; return await Task.detached { client.p2pAvailable() }.value }
    func connectP2P(config: JSON, signaling: WireConnection, credentials: JSON, generation: UInt64, useStun: Bool) async throws -> JSON {
        let config = try config.encoded(), credentials = try credentials.encoded(), client = client, signal = signaling.client
        let value = try await Task.detached(priority: .userInitiated) { try client.connectP2p(configJson: config, signaling: signal, credentialsJson: credentials, generation: generation, useStun: useStun) }.value
        return try JSON(text: value)
    }
}
struct DefiniteRejection: WireRejection, LocalizedError {
    let code: String
    var errorDescription: String? {
        switch code {
        case "unsupported", "-32601": return "电脑端暂不支持此功能，请更新电脑助手。"
        case "owner_uncertain", "multiple_owners", "not_owner", "thread_owner_changed": return "会话正在由其他运行端管理，请在电脑上确认后继续。"
        case "device_limit_reached": return "配对设备已达上限，请在电脑上移除旧设备。"
        default: return "电脑没有接受这次操作，输入已保留。"
        }
    }
}
