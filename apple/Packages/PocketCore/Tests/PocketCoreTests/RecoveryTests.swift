import XCTest
@testable import PocketCore

final class RecoveryTests: XCTestCase {
    func testDraftSnapshotReadsTextAndRevisionFromOneStoreState() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let reader = try PocketStore(root: root), writer = try PocketStore(root: root)
        try await writer.saveDraft("sent", scope: "thread", revision: 7)
        let before = try await reader.readDraft(scope: "thread")
        try await writer.consumeDraft(scope: "thread", sent: "sent", revision: 7)
        let after = try await reader.readDraft(scope: "thread")
        XCTAssertEqual(before, DraftSnapshot(text: "sent", revision: 7))
        XCTAssertEqual(after, DraftSnapshot(text: "", revision: 8))
        try await writer.saveDraft(before.text, scope: "thread", revision: before.revision)
        let retained = try await reader.readDraft(scope: "thread")
        XCTAssertEqual(retained, after)
    }
    func testReceiptRecoveryNeverRedispatchesAndAbsenceKeepsOutcomeUnknown() async throws {
        let transport = ScriptedTransport([["status": "not_found"], ["status": "unknown"], ["status": "accepted"]])
        let absent = try await CommandRecovery.read(transport: transport, commandID: "original")
        let uncertain = try await CommandRecovery.read(transport: transport, commandID: "original")
        let accepted = try await CommandRecovery.read(transport: transport, commandID: "original")
        XCTAssertNil(absent.terminalState); XCTAssertNil(uncertain.terminalState); XCTAssertEqual(accepted.terminalState, .accepted)
        let calls = await transport.requests(), ids = await transport.commandIDs()
        XCTAssertEqual(calls.map(\.method), Array(repeating: "commands/status", count: 3))
        XCTAssertTrue(calls.allSatisfy { $0.params == ["commandId": "original"] })
        XCTAssertTrue(ids.allSatisfy { $0 == nil })
    }
    private var edit: JSON { ["runtimeId": "runtime", "threadId": "thread", "preparation": ["editToken": "token", "version": "before"]] }
    private func status(_ value: String) -> JSON { ["runtimeId": "runtime", "threadId": "thread", "editToken": "token", "version": "after", "status": .string(value)] }
    private func command(_ method: String, state: DeliveryState) -> OutboxEntry {
        var entry = OutboxEntry(computer: "c", scope: "scope", action: WireAction(method, ["runtimeId": "runtime", "threadId": "thread", "editToken": "token", "preparedInput": "token", "method": "turn/start", "params": ["threadId": "thread"]]))
        entry.state = state; return entry
    }
    func testCrashAfterRevertUsesReadOnlyStatusWithoutReplayingMutation() async throws {
        let transport = ScriptedTransport([status("reverted")])
        let revert = command("thread/edit/revert", state: .unknown)
        let recovered = try await EditRecovery.read(transport: transport, record: edit, commands: [revert])
        XCTAssertEqual(recovered.phase, .reverted); XCTAssertEqual(recovered.version, "after")
        XCTAssertEqual(recovered.acceptedCommands, [revert.id])
        let calls = await transport.requests(); XCTAssertEqual(calls.map(\.method), ["thread/edit/status"])
    }
    func testUnknownSendIsNotReenabledByRevertedStatus() throws {
        let recovered = try EditRecovery.resolve(record: edit, commands: [command("codex/request", state: .unknown)], status: status("reverted"))
        XCTAssertEqual(recovered.phase, .unknownSend); XCTAssertFalse(recovered.finished)
    }
    func testSentEditFinishesButExpiredEditRetainsDraft() throws {
        XCTAssertTrue(try EditRecovery.resolve(record: edit, commands: [], status: status("sent")).finished)
        let expired = try EditRecovery.resolve(record: edit, commands: [], status: status("expired"))
        XCTAssertFalse(expired.finished); XCTAssertEqual(expired.phase, .expired)
        var wrong = status("sent"); wrong["editToken"] = "another"
        XCTAssertThrowsError(try EditRecovery.resolve(record: edit, commands: [], status: wrong))
    }
    func testPushRefreshHasHeadroomBeforeThirtyDayExpiryAndHandlesRotation() {
        let date = Date(timeIntervalSince1970: 1000), value = PushRegistration(token: "token", environment: "production", confirmedAt: Date(timeIntervalSince1970: 1000))
        XCTAssertFalse(value.needsRefresh(token: "token", environment: "production", now: date.addingTimeInterval(19 * 86400)))
        XCTAssertTrue(value.needsRefresh(token: "token", environment: "production", now: date.addingTimeInterval(20 * 86400)))
        XCTAssertTrue(value.needsRefresh(token: "rotated", environment: "production", now: date))
        XCTAssertTrue(value.needsRefresh(token: "token", environment: "sandbox", now: date))
    }
    func testColdLaunchNotificationAndTokenWaitForInitializedConsumer() {
        var inbox = NotificationInbox()
        let route = PendingPushRoute(eventID: "11111111-1111-1111-1111-111111111111", computerID: "computer")!
        inbox.receive(route); inbox.receiveToken("apns-token"); inbox.receiveNote(7)
        XCTAssertNil(inbox.take(ready: false))
        let delivery = inbox.take(ready: true)
        XCTAssertEqual(delivery?.0, route); XCTAssertEqual(delivery?.1, "apns-token"); XCTAssertEqual(delivery?.2, 7)
        XCTAssertNil(inbox.take(ready: true)?.0)
    }
    func testAcceptedDraftDoesNotDeleteSameTextTypedAgainAtNewRevision() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PocketStore(root: root)
        try await store.saveDraft("same text", scope: "thread", revision: 2)
        try await store.consumeDraft(scope: "thread", sent: "same text", revision: 1)
        let kept = try await store.get(String.self, bucket: "draft", key: "thread")
        XCTAssertEqual(kept, "same text")
        try await store.consumeDraft(scope: "thread", sent: "same text", revision: 2)
        let cleared = try await store.get(String.self, bucket: "draft", key: "thread"); XCTAssertNil(cleared)
        try await store.saveDraft("same text", scope: "thread", revision: 2)
        let delayed = try await store.get(String.self, bucket: "draft", key: "thread"); XCTAssertNil(delayed)
    }
    func testFinishedEditorCannotBeRestoredByDelayedSave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PocketStore(root: root)
        try await store.saveEdit(edit, scope: "thread")
        try await store.finishEdit(scope: "thread", token: "token")
        try await store.saveEdit(edit, scope: "thread")
        let restored = try await store.get(JSON.self, bucket: "edit", key: "thread"); XCTAssertNil(restored)
        var replacement = edit; replacement["preparation"]["editToken"] = "new-token"
        try await store.saveEdit(replacement, scope: "thread")
        try await store.finishEdit(scope: "thread", token: "token")
        let kept = try await store.get(JSON.self, bucket: "edit", key: "thread")
        XCTAssertEqual(kept?["preparation"]["editToken"], "new-token")
    }
    func testReceiptForAnotherThreadCannotFinishEditor() throws {
        var other = command("codex/request", state: .accepted)
        other.params["params"]["threadId"] = "another-thread"
        let recovered = try EditRecovery.resolve(record: edit, commands: [other], status: status("reverted"))
        XCTAssertFalse(recovered.finished)
        XCTAssertEqual(recovered.phase, .reverted)
    }
    func testGlobalUncertaintyIsCheckedInsideAtomicClaim() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PocketStore(root: root)
        let global = OutboxEntry(computer: "c", scope: "global", action: WireAction("runtime/ensure"))
        let send = OutboxEntry(computer: "c", scope: "thread", action: WireAction("codex/request"))
        try await store.enqueue(global); try await store.enqueue(send)
        _ = try await store.claim(global.id)
        let blocked = try await store.claim(send.id); XCTAssertNil(blocked)
        try await store.settle(global.id, state: .rejected)
        let allowed = try await store.claim(send.id); XCTAssertNotNil(allowed)
    }
}
