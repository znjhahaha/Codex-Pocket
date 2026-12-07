import XCTest
import PocketWire
import PocketCore
@testable import CodexPocket

private struct RejectingConnectionTransport: PocketTransport {
    let failure: PocketWireError
    func connect(config: JSON) async throws {}
    func disconnect() async {}
    func nextEvent() async throws -> JSON? { nil }
    func request(method: String, params: JSON, commandID: String?, timeout: UInt32) async throws -> JSON { throw failure }
}

final class ConnectionErrorTests: XCTestCase {
    func testHistoryReadErrorsNeverClaimAnInputWasRejected() {
        for code in ["payload_too_large", "request_timeout", "runtime_offline", "native_history_unavailable", "not_found", "remote_error"] {
            let message = WireConnection.historyMessage(for: DefiniteRejection(code: code))
            XCTAssertFalse(message.contains("输入")); XCTAssertFalse(message.contains("没有接受"))
            XCTAssertTrue(message.contains("读取") || message.contains("历史") || message.contains("会话"))
        }
        XCTAssertTrue(WireConnection.historyMessage(for: DefiniteRejection(code: "payload_too_large")).contains("上限"))
        XCTAssertTrue(WireConnection.historyMessage(for: PocketWireError.Transport(code: "timeout")).contains("读取超时"))
        XCTAssertTrue(WireConnection.historyMessage(for: PocketError.protocolFailure("history_changed")).contains("变化"))
        XCTAssertTrue(DefiniteRejection(code: "rejected").localizedDescription.contains("输入已保留"))
    }
    func testNonReadWithoutCommandIDRetainsOperationRejectionMeaning() async throws {
        for failure in [PocketWireError.Rejected(code: "remote_error"), .InvalidInput(code: "remote_error")] {
            let connection = WireConnection(testing: RejectingConnectionTransport(failure: failure))
            for method in ["pair/hello", "threads/takeover"] {
                do {
                    _ = try await connection.request(method: method, params: [:], commandID: nil)
                    XCTFail("Non-read request was accepted")
                } catch let error as DefiniteRejection {
                    XCTAssertEqual(error.code, "remote_error")
                    XCTAssertEqual(error.localizedDescription, "电脑没有接受这次操作，输入已保留。")
                    XCTAssertFalse(error.localizedDescription.contains("读取"))
                }
            }
        }
    }
    func testDirectFallbackReportsOnlyAnActualFailedAttempt() {
        XCTAssertEqual(WireConnection.directFallback(for: PocketWireError.Transport(code: "p2p_timeout")), "direct_timeout")
        XCTAssertEqual(WireConnection.directFallback(for: PocketWireError.Transport(code: "p2p_unavailable")), "direct_unavailable")
        XCTAssertNil(WireConnection.directFallback(for: PocketError.staleConnection))
        XCTAssertNil(WireConnection.directFallback(for: CancellationError()))
    }
    func testPublicRelayTLSUsesIOSSystemTrust() async throws {
        guard let url = ProcessInfo.processInfo.environment["POCKET_PUBLIC_TLS_PROBE"] else {
            throw XCTSkip("Set POCKET_PUBLIC_TLS_PROBE to an authorized relay WebSocket URL")
        }
        let connection = WireConnection()
        let configuration: JSON = ["relayUrl": "", "room": "diagnostic", "phoneToken": "invalid-diagnostic-token", "certificateSha256": .string(String(repeating: "0", count: 64)), "policy": "public", "routes": [["id": "probe", "kind": "relay", "url": .string(url), "priority": 0]]]
        do {
            try await connection.connect(config: configuration)
            await connection.disconnect()
            XCTFail("The unauthenticated diagnostic probe must be rejected")
        } catch PocketWireError.Transport(let code) {
            // An HTTP authorization rejection proves the outer TLS chain and
            // server name were accepted by iOS before any Pocket credentials.
            XCTAssertEqual(code, "relay_unauthorized")
        }
    }
    @MainActor func testTLSFailureDoesNotMasqueradeAsAStorageProblem() {
        let message = PocketModel.friendly(PocketWireError.Transport(code: "relay_tls"))
        XCTAssertTrue(message.contains("证书"))
        XCTAssertFalse(message.contains("资料仍在"))
    }
    @MainActor func testExpiredRelayCredentialAsksForNewPairingCode() {
        let message = PocketModel.friendly(PocketWireError.Transport(code: "relay_unauthorized"))
        XCTAssertTrue(message.contains("配对码"))
    }
    @MainActor func testTimeoutExplainsConnectionFailure() {
        let message = PocketModel.friendly(PocketWireError.Transport(code: "timeout"))
        XCTAssertTrue(message.contains("连接超时"))
    }
    @MainActor func testInterruptedHandshakeDoesNotBlamePairingCode() {
        let message = PocketModel.friendly(PocketWireError.Transport(code: "tls_handshake"))
        XCTAssertTrue(message.contains("加密连接"))
        XCTAssertFalse(message.contains("配对码"))
    }
}
