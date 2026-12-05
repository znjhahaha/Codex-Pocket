import XCTest
import PocketWire
import PocketCore
@testable import CodexPocket

final class ConnectionErrorTests: XCTestCase {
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
