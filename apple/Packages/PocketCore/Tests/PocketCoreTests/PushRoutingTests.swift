import XCTest
@testable import PocketCore

final class PushRoutingTests: XCTestCase {
    private let event = "11111111-1111-1111-1111-111111111111"
    private func pairing(_ id: String, device: String) throws -> PairedComputer {
        let raw: JSON = ["v": 1, "expiresAt": 200, "relayUrl": "wss://relay.example", "room": "room", "phoneToken": "secret", "certificateSha256": .string(String(repeating: "a", count: 64)), "pairingToken": "once"]
        return try PairedComputer(code: PairingCode(text: raw.encoded(), now: 100), reply: ["computerId": .string(id), "deviceId": .string(device), "deviceSecret": "credential"])
    }
    func testDeviceOriginSelectsSecondPairedHostInsteadOfCurrentHost() throws {
        let first = try pairing("one", device: "phone-one"), second = try pairing("two", device: "phone-two")
        let push = PendingPushRoute(eventID: event, deviceID: second.deviceID)!
        XCTAssertEqual(try push.origin(in: [first, second], current: first)?.id, "two")
    }
    func testUnknownDeviceAndConflictingOriginsNeverFallBackToCurrentHost() throws {
        let first = try pairing("one", device: "phone-one"), second = try pairing("two", device: "phone-two")
        XCTAssertThrowsError(try PendingPushRoute(eventID: event, deviceID: "unknown")!.origin(in: [first, second], current: first))
        XCTAssertThrowsError(try PendingPushRoute(eventID: event, computerID: "one", deviceID: "phone-two")!.origin(in: [first, second], current: first))
        XCTAssertEqual(try PendingPushRoute(eventID: event, computerID: "two", deviceID: "phone-two")!.origin(in: [first, second], current: first)?.id, "two")
    }
    func testDeviceOriginSurvivesColdPersistenceAndInitializationBuffer() throws {
        let first = try pairing("one", device: "phone-one"), second = try pairing("two", device: "phone-two")
        let push = PendingPushRoute(eventID: event, deviceID: "phone-two")!
        let restored = try JSONDecoder().decode(PendingPushRoute.self, from: JSONEncoder().encode(push))
        var inbox = NotificationInbox(); inbox.receive(restored)
        XCTAssertNil(inbox.take(ready: false))
        let delivered = inbox.take(ready: true)?.0
        XCTAssertEqual(delivered?.deviceID, "phone-two")
        XCTAssertEqual(try delivered?.origin(in: [first, second], current: first)?.id, "two")
    }
    func testStoredComputerDeepLinksRemainCompatible() throws {
        let first = try pairing("one", device: "phone-one"), second = try pairing("two", device: "phone-two")
        let legacy: JSON = ["eventID": .string(event), "computerID": "two"]
        let route = try JSONDecoder().decode(PendingPushRoute.self, from: Data(legacy.encoded().utf8))
        XCTAssertNil(route.deviceID)
        XCTAssertEqual(try route.origin(in: [first, second], current: first)?.id, "two")
    }
}
