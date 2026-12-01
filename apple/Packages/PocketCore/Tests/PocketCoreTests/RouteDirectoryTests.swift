import XCTest
@testable import PocketCore

final class RouteDirectoryTests: XCTestCase {
    private func pairing() throws -> PairedComputer {
        let raw: JSON = ["v": 1, "expiresAt": 200, "relayUrl": "wss://relay.example", "room": "room", "phoneToken": "secret", "certificateSha256": .string(String(repeating: "a", count: 64)), "pairingToken": "once", "computerName": "Host"]
        return try PairedComputer(code: PairingCode(text: raw.encoded(), now: 100), reply: ["computerId": "c", "deviceId": "d", "deviceSecret": "credential"])
    }
    private var lan: JSON { ["id": "lan", "kind": "lan", "url": "tls://192.168.1.2:43821", "priority": 0] }
    func testAuthenticatedDirectoryPreservesPinCredentialsAndSSH() throws {
        var paired = try pairing(); paired.config["ssh"] = ["host": "example", "authentication": ["kind": "password", "value": "kept"]]
        let next = try RouteDirectory.updating(paired, from: ["computerId": "c", "routes": .array([lan]), "routePolicy": "lan", "phoneToken": "replacement", "certificateSha256": "replacement"])
        XCTAssertEqual(next.config["routes"], .array([lan])); XCTAssertEqual(next.config["policy"], "lan")
        XCTAssertEqual(next.config["certificateSha256"], paired.config["certificateSha256"]); XCTAssertEqual(next.config["phoneToken"], "secret")
        XCTAssertEqual(next.config["ssh"], paired.config["ssh"]); XCTAssertEqual(next.deviceSecret, "credential")
    }
    func testTransientEmptyDirectoryRetainsLastUsableEndpoint() throws {
        var paired = try pairing(); paired.config["routes"] = .array([lan])
        let next = try RouteDirectory.updating(paired, from: ["computerId": "c", "routes": [], "policy": "automatic"])
        XCTAssertEqual(next.config["routes"], .array([lan]))
    }
    func testInvalidOrWrongComputerDirectoryDoesNotReplacePairing() throws {
        let paired = try pairing()
        XCTAssertThrowsError(try RouteDirectory.updating(paired, from: ["computerId": "other", "routes": .array([lan])]))
        var publicLAN = lan; publicLAN["url"] = "tls://8.8.8.8:443"
        XCTAssertThrowsError(try RouteDirectory.updating(paired, from: ["routes": .array([publicLAN])]))
        XCTAssertThrowsError(try RouteDirectory.updating(paired, from: ["routes": .array([lan, lan])]))
        XCTAssertEqual(paired.config["phoneToken"], "secret")
    }
    func testDeviceRevokePayloadAndExactReceipt() throws {
        let device = PairedDevice(["id": "phone", "name": "My phone", "createdAt": 100])!
        XCTAssertEqual(device.revokeAction.method, "devices/revoke")
        XCTAssertEqual(device.revokeAction.params, ["deviceId": "phone"])
        XCTAssertNoThrow(try device.verifyRevocation(["deviceId": "phone", "revoked": true]))
        XCTAssertThrowsError(try device.verifyRevocation(["deviceId": "another", "revoked": true]))
        XCTAssertNoThrow(try device.verifyRevocation(["deviceId": "phone", "revoked": false]))
        XCTAssertThrowsError(try device.verifyRevocation(["deviceId": "phone"]))
    }
    func testIPv6LANAndUnsignedPriorityMatchTransportContract() throws {
        let paired = try pairing()
        for address in ["[::1]", "[fd00::1234]"] {
            var route = lan; route["url"] = .string("tls://\(address):43821"); route["priority"] = .integer(Int64(UInt32.max))
            XCTAssertNoThrow(try RouteDirectory.updating(paired, from: ["routes": .array([route])]))
        }
        for address in ["[2001:4860::8888]", "[fe80::1]", "127.0.0.1.evil.example"] {
            var route = lan; route["url"] = .string("tls://\(address):43821")
            XCTAssertThrowsError(try RouteDirectory.updating(paired, from: ["routes": .array([route])]))
        }
    }
}
