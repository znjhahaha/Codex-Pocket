import XCTest
@testable import PocketCore

final class AdmissionTests: XCTestCase {
    func testTransportSuccessAloneCannotAcceptAssistantMessage() {
        XCTAssertEqual(Admission.assistantReceipt(["status": "accepted"], commandID: "a"), .unknown)
        XCTAssertEqual(Admission.assistantReceipt(["commandId": "other", "accepted": true], commandID: "a"), .unknown)
        XCTAssertEqual(Admission.assistantReceipt(["commandId": "a", "accepted": "true"], commandID: "a"), .unknown)
        XCTAssertEqual(Admission.assistantReceipt(["commandId": "a", "accepted": true], commandID: "a"), .accepted)
        XCTAssertEqual(Admission.assistantReceipt(["commandId": "a", "accepted": true, "status": "unknown"], commandID: "a"), .unknown)
    }
    func testAPNsNeverRegistersAgainstLegacyHuaweiHelper() {
        XCTAssertFalse(Admission.apns(capabilities: ["push/register"], status: ["configured": true], environment: "sandbox"))
        XCTAssertFalse(Admission.apns(capabilities: ["push/register", "push.apns.v1"], status: ["configured": false], environment: "sandbox"))
        XCTAssertTrue(Admission.apns(capabilities: ["push/register", "push.apns.v1"], status: ["configured": true], environment: "production"))
        XCTAssertFalse(Admission.apns(capabilities: ["push/register", "push.apns.v1"], status: ["configured": true], environment: "development"))
    }
    func testReusedSSHHostPortOverridesRequestedPort() throws {
        let updated = try Admission.sshTarget(["backendPort": 18443, "hostKey": "retained"], pairing: ["routes": [["kind": "lan", "url": "tls://127.0.0.1:32345"]]])
        XCTAssertEqual(updated["backendPort"], 32345)
        XCTAssertEqual(updated["hostKey"], "retained")
        XCTAssertThrowsError(try Admission.sshTarget([:], pairing: ["routes": [["kind": "public", "url": "wss://example.com:443"]]]))
    }
    func testOnlyRecentLastRetainedMessageResumesAutomatically() {
        let operation: JSON = ["id": "op", "role": "Coordinator", "phase": "Paused", "suspended": false, "expected_generation": "g", "user_message_ids": ["a"], "handoffRecovery": ["action": "resume_original_handoff", "operationId": "op", "generation": "g", "messageIds": ["a"]]]
        XCTAssertTrue(Admission.resumeHandoff(operation, lastMessage: ["id": "user:a", "role": "User", "at_ms": 1000], now: 2000))
        XCTAssertFalse(Admission.resumeHandoff(operation, lastMessage: ["id": "b", "role": "User", "at_ms": 1500], now: 2000))
        XCTAssertFalse(Admission.resumeHandoff(operation, lastMessage: ["id": "a", "role": "User", "at_ms": 1000], now: 100_000_000))
        XCTAssertFalse(Admission.resumeHandoff(operation, lastMessage: ["id": "a", "role": "Assistant", "at_ms": 1000], now: 2000))
    }
    func testScheduleTimezoneCoversDSTAndSerializesExactInstant() throws {
        let now = Date(timeIntervalSince1970: 1_735_689_600)
        let zone = try AssistantSchedule.zone("America/New_York", now: now)
        XCTAssertEqual(zone["initial_offset_seconds"], -18000)
        XCTAssertGreaterThanOrEqual(zone["transitions"].array.count, 2)
        let spec = try AssistantSchedule.spec(prompt: "Review", kind: "Once", date: now.addingTimeInterval(3600), zone: "America/New_York", interval: 1, now: now)
        XCTAssertEqual(spec["kind"]["Once"]["at_ms"].int, Int64(now.addingTimeInterval(3600).timeIntervalSince1970 * 1000))
    }
}
