import XCTest
@testable import PocketCore

final class PersistenceTests: XCTestCase {
    func testInterruptedDispatchSurvivesRestartWithoutReplay() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try PocketStore(root: root)
        let command = OutboxEntry(computer: "c", scope: "s", action: WireAction("assistant/send", ["message": "once"]), id: "command")
        try await first.enqueue(command)
        let claim = try await first.claim(command.id); XCTAssertNotNil(claim)
        let second = try PocketStore(root: root)
        try await second.recoverInterrupted(computer: "c")
        let retry = try await second.claim(command.id); XCTAssertNil(retry)
        let saved = try await second.entry(command.id); XCTAssertEqual(saved?.state, .unknown)
        try await second.settle(command.id, state: .accepted)
        try await first.settle(command.id, state: .unknown)
        let settled = try await second.entry(command.id); XCTAssertEqual(settled?.state, .accepted)
    }
    func testReceiptDoesNotEraseNewDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PocketStore(root: root)
        try await store.put("new message", bucket: "draft", key: "s")
        try await store.consumeDraft(scope: "s", sent: "old message")
        let draft = try await store.get(String.self, bucket: "draft", key: "s")
        XCTAssertEqual(draft, "new message")
    }
    func testUnknownBlocksSameConversationButNotAnother() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PocketStore(root: root)
        for (id, scope) in [("a", "one"), ("b", "one"), ("c", "two")] {
            try await store.enqueue(OutboxEntry(computer: "host", scope: scope, action: WireAction("assistant/send"), id: id))
        }
        _ = try await store.claim("a"); try await store.settle("a", state: .unknown)
        let blocked = try await store.claim("b"), independent = try await store.claim("c")
        XCTAssertNil(blocked); XCTAssertNotNil(independent)
    }
    func testAttachmentTraversalRejected() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PocketStore(root: root)
        do { _ = try await store.assetURL("1/../../secret"); XCTFail("Traversal was accepted") } catch {}
    }
}
