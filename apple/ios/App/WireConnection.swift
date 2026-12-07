import Foundation
import PocketCore
import PocketWire

/// The generated synchronous client is thread safe. Polling and requests use separate detached tasks.
final class WireConnection: PocketTransport, @unchecked Sendable {
    private let client = PocketClient()
    private let activity = TransportActivity()
    #if DEBUG
    private let testing: (any PocketTransport)?
    init() { testing = nil }
    /// Exercises the model's actual read path without contacting a computer.
    init(testing: any PocketTransport) { self.testing = testing }
    #endif
    static func readMessage(code: String) -> String {
        switch code {
        case "payload_too_large": return "读取内容超过上限，请尝试较短的会话或在电脑端查看。"
        case "timeout", "request_timeout": return "电脑读取超时，请稍后重新读取。"
        case "offline", "disconnected", "closed", "runtime_offline", "runtime_unavailable": return "会话读取连接已断开，连接恢复后会继续读取。"
        case "native_history_unavailable": return "电脑暂时无法读取这条会话的历史，请稍后重新读取。"
        case "not_found": return "电脑未找到这条会话，请刷新列表确认。"
        case "unsupported", "unsupported_method", "method_not_found", "-32601": return "电脑助手不支持此读取，请更新电脑助手。"
        case "unauthorized", "forbidden", "revoked", "device_revoked": return "读取被拒绝，请检查电脑上的配对与访问权限。"
        default: return "电脑暂时无法读取所需内容，请稍后重试。"
        }
    }
    static func historyMessage(for error: Error) -> String {
        if let rejection = error as? any WireRejection { return readMessage(code: rejection.code) }
        if let wire = error as? PocketWireError, case .Transport(let code) = wire {
            if ["relay_tls", "tls_configuration", "tls_handshake", "relay_unauthorized"].contains(code), let message = message(for: error) { return message }
            return readMessage(code: code)
        }
        if let failure = error as? PocketError {
            switch failure {
            case .protocolFailure(let code):
                if ["history_changed", "history_epoch", "history_reader_changed"].contains(code) { return "会话在读取期间发生变化，请重新读取。" }
                return "电脑返回的会话历史无法使用，请稍后重新读取。"
            case .storage: return failure.localizedDescription
            default: break
            }
        }
        return "暂时无法读取这段会话，请稍后重新读取。"
    }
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
            #if DEBUG
            if let testing { return try await testing.request(method: method, params: params, commandID: commandID, timeout: timeout) }
            #endif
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
