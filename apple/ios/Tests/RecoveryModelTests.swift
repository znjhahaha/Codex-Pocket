import XCTest
import PocketCore
@testable import CodexPocket

final class RecoveryModelTests: XCTestCase {
    @MainActor private func fixture() throws -> (PocketModel, PocketStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root), model = PocketModel()
        let raw: JSON = ["v": 1, "expiresAt": 200, "relayUrl": "wss://relay.example", "room": "room", "phoneToken": "secret", "certificateSha256": .string(String(repeating: "a", count: 64)), "pairingToken": "once"]
        model.store = store
        model.computer = try PairedComputer(code: PairingCode(text: raw.encoded(), now: 100), reply: ["computerId": "c", "deviceId": "d", "deviceSecret": "credential"])
        model.selected = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        return (model, store, root)
    }
    @MainActor func testAcceptedReceiptClearsDisplayedDraftAndPersistedDraft() async throws {
        let (model, store, root) = try fixture()
        defer { model.draftTask?.cancel(); try? FileManager.default.removeItem(at: root) }
        let scope = model.selected!.id
        model.draft = "sent"; model.draftRevision = 4
        try await store.saveDraft("sent", scope: scope, revision: 4)
        let entry = OutboxEntry(computer: "c", scope: scope, action: WireAction("codex/request"), draft: "sent", draftRevision: 4)
        try await model.acknowledgeDraft(entry)
        model.draftTask?.cancel()
        XCTAssertEqual(model.draft, ""); XCTAssertEqual(model.draftRevision, 5)
        let saved = try await store.get(String.self, bucket: "draft", key: scope)
        XCTAssertNil(saved)
    }
    @MainActor func testReceiptPreservesSameTextTypedAgainInComposer() async throws {
        let (model, store, root) = try fixture()
        defer { model.draftTask?.cancel(); try? FileManager.default.removeItem(at: root) }
        let scope = model.selected!.id
        model.draft = "again"; model.draftRevision = 5
        try await store.saveDraft("again", scope: scope, revision: 5)
        let entry = OutboxEntry(computer: "c", scope: scope, action: WireAction("codex/request"), draft: "again", draftRevision: 4)
        try await model.acknowledgeDraft(entry)
        XCTAssertEqual(model.draft, "again"); XCTAssertEqual(model.draftRevision, 5)
    }
    @MainActor func testReceiptClearsMatchingAssistantDraftWithoutTouchingConversationDraft() async throws {
        let (model, store, root) = try fixture()
        defer { model.assistantDraftTask?.cancel(); try? FileManager.default.removeItem(at: root) }
        model.draft = "other conversation"; model.assistantDraft = " assistant message \n"; model.assistantDraftRevision = 3
        let scope = model.assistantScope
        try await store.saveDraft(model.assistantDraft, scope: scope, revision: 3)
        let entry = OutboxEntry(computer: "c", scope: scope, action: WireAction("assistant/send"), draft: model.assistantDraft, draftRevision: 3)
        try await model.acknowledgeDraft(entry)
        XCTAssertEqual(model.assistantDraft, ""); XCTAssertEqual(model.draft, "other conversation")
    }
    @MainActor func testQueuedEventIncludedInSnapshotDoesNotAppendTwice() async throws {
        let (model, _, root) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        model.cursors["r"] = EventCursor(epoch: "epoch", sequence: 10)
        model.timeline.snapshot([["id": "turn", "status": "inProgress", "items": [["id": "item", "type": "agentMessage", "text": "Hello world"]]]])
        model.timeline.cursor = EventCursor(epoch: "epoch", sequence: 12)
        func envelope(_ sequence: Int64, _ text: String) -> JSON {
            ["runtimeId": "r", "cursor": ["epoch": "epoch", "sequence": .integer(sequence)], "event": ["method": "item/agentMessage/delta", "params": ["threadId": "thread", "turnId": "turn", "itemId": "item", "delta": .string(text)]]]
        }
        try await model.consumeEvent(envelope(11, "Hello"))
        try await model.consumeEvent(envelope(12, " world"))
        XCTAssertEqual(model.timeline.items.first?.text, "Hello world")
        try await model.consumeEvent(envelope(13, "!"))
        XCTAssertEqual(model.timeline.items.first?.text, "Hello world!")
        XCTAssertEqual(model.timeline.observedTurns, ["turn"])
    }
}
