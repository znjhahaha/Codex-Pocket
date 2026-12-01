import XCTest
@testable import PocketCore
@testable import CodexPocket

final class RecoveryModelTests: XCTestCase {
    @MainActor func testImportedAttachmentSurvivesAbandonedRestorationAndOfflineReopen() async throws {
        let (model, store) = try fixture(), scope = model.selected!.id
        let sent = DraftAttachment(id: "sent", input: ["type": "pocketImage", "attachmentId": "remote"], name: "photo.png")
        let imported = DraftAttachment(id: "imported", input: sent.input, name: sent.name)
        try await store.saveAttachmentDraft(AttachmentDraft(items: [sent], revision: 8), scope: scope)
        _ = model.beginDraftRestoration(scope: scope)
        try await model.acknowledgeDraft(OutboxEntry(computer: "c", scope: scope, action: WireAction("codex/request"), attachmentIDs: [sent.id]))
        try await model.keepAttachment(imported, scope: scope)
        await model.closeChat()
        model.attachmentDraft = AttachmentDraft()
        // No publishAttachments or network reconciliation before reopening.
        let restored = try await store.readAttachmentDraft(scope: scope)
        XCTAssertEqual(restored.items, [imported]); XCTAssertTrue(restored.consumed.contains(sent.id))
    }
    @MainActor func testImageOnlyReceiptClearsOnlySentAttachmentAndFencesStaleRestore() async throws {
        let (model, store) = try fixture(), scope = model.selected!.id
        let sent = DraftAttachment(id: "sent", input: ["type": "pocketImage", "attachmentId": "remote"], name: "photo.png")
        let added = DraftAttachment(id: "added", input: sent.input, name: sent.name)
        let before = AttachmentDraft(items: [sent], revision: 4)
        try await store.saveAttachmentDraft(before, scope: scope)
        // The store read has returned, but its old snapshot is not yet published.
        model.attachmentDraft = AttachmentDraft(items: [added], revision: 1)
        let entry = OutboxEntry(computer: "c", scope: scope, action: WireAction("codex/request"), attachmentIDs: [sent.id])
        try await model.acknowledgeDraft(entry)
        model.publishAttachments(before, scope: scope)
        XCTAssertEqual(model.attachmentDraft.items, [added])
        await model.saveDrafts()
        let saved = try await store.readAttachmentDraft(scope: scope)
        XCTAssertEqual(saved.items, [added]); XCTAssertTrue(saved.consumed.contains(sent.id))
    }
    @MainActor func testReceiptForAnotherConversationDoesNotRemoveCurrentAttachments() async throws {
        let (model, store) = try fixture()
        let current = DraftAttachment(id: "current", input: ["type": "text", "text": "file contents"], name: "file.txt")
        model.attachmentDraft = AttachmentDraft(items: [current], revision: 2)
        let other = OutboxEntry(computer: "c", scope: "other", action: WireAction("codex/request"), attachmentIDs: [current.id])
        try await model.acknowledgeDraft(other)
        XCTAssertEqual(model.attachmentDraft.items, [current])
        let receipt = try await store.readAttachmentDraft(scope: "other")
        XCTAssertTrue(receipt.items.isEmpty); XCTAssertEqual(receipt.consumed, [current.id])
    }
    @MainActor func testReceiptBetweenAtomicReadAndPublicationCannotResurrectSentDraft() async throws {
        let (model, store) = try fixture()
        let scope = model.selected!.id
        try await store.saveDraft("sent", scope: scope, revision: 7)
        let ticket = model.beginDraftRestoration(scope: scope)
        let snapshot = try await store.readDraft(scope: scope)
        let accepted = OutboxEntry(computer: "c", scope: scope, action: WireAction("codex/request"), draft: "sent", draftRevision: 7)
        try await model.acknowledgeDraft(accepted)
        model.publishDraft(snapshot, ticket: ticket)
        XCTAssertEqual(model.draft, ""); XCTAssertEqual(model.draftRevision, 8)
        await model.saveDrafts()
        let after = try await store.readDraft(scope: scope)
        XCTAssertEqual(after, DraftSnapshot(revision: 8))
    }
    @MainActor func testTypingDuringRestoreSurvivesReceiptAndRebasesAboveStoredRevision() async throws {
        let (model, store) = try fixture()
        let scope = model.selected!.id
        try await store.saveDraft("old", scope: scope, revision: 7)
        let ticket = model.beginDraftRestoration(scope: scope)
        let snapshot = try await store.readDraft(scope: scope)
        model.updateDraft("new typing")
        try await model.acknowledgeDraft(OutboxEntry(computer: "c", scope: scope, action: WireAction("codex/request"), draft: "old", draftRevision: 7))
        model.publishDraft(snapshot, ticket: ticket)
        XCTAssertEqual(model.draft, "new typing"); XCTAssertGreaterThan(model.draftRevision, 8)
        await model.saveDrafts()
        let kept = try await store.readDraft(scope: scope)
        XCTAssertEqual(kept.text, "new typing"); XCTAssertEqual(kept.revision, model.draftRevision)
    }
    @MainActor func testAssistantReceiptBeforePublicationRejectsOldSnapshot() async throws {
        let (model, store) = try fixture()
        let scope = model.assistantScope
        try await store.saveDraft("assistant send", scope: scope, revision: 3)
        let ticket = model.beginDraftRestoration(scope: scope, assistant: true)
        let snapshot = try await store.readDraft(scope: scope)
        try await model.acknowledgeDraft(OutboxEntry(computer: "c", scope: scope, action: WireAction("assistant/send"), draft: "assistant send", draftRevision: 3))
        model.publishDraft(snapshot, ticket: ticket)
        XCTAssertEqual(model.assistantDraft, ""); XCTAssertEqual(model.assistantDraftRevision, 4)
    }
    @MainActor private func fixture() throws -> (PocketModel, PocketStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root), model = PocketModel()
        let raw: JSON = ["v": 1, "expiresAt": 200, "relayUrl": "wss://relay.example", "room": "room", "phoneToken": "secret", "certificateSha256": .string(String(repeating: "a", count: 64)), "pairingToken": "once"]
        model.store = store
        model.computer = try PairedComputer(code: PairingCode(text: raw.encoded(), now: 100), reply: ["computerId": "c", "deviceId": "d", "deviceSecret": "credential"])
        model.selected = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        addTeardownBlock {
            let tasks = await MainActor.run {
                let tasks = [model.draftTask, model.assistantDraftTask].compactMap { $0 }
                for task in tasks { task.cancel() }
                return tasks
            }
            for task in tasks { await task.value }
            await MainActor.run { model.store = nil }
            try await store.close()
            try FileManager.default.removeItem(at: root)
        }
        return (model, store)
    }
    @MainActor func testAcceptedReceiptClearsDisplayedDraftAndPersistedDraft() async throws {
        let (model, store) = try fixture()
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
        let (model, store) = try fixture()
        let scope = model.selected!.id
        model.draft = "again"; model.draftRevision = 5
        try await store.saveDraft("again", scope: scope, revision: 5)
        let entry = OutboxEntry(computer: "c", scope: scope, action: WireAction("codex/request"), draft: "again", draftRevision: 4)
        try await model.acknowledgeDraft(entry)
        XCTAssertEqual(model.draft, "again"); XCTAssertEqual(model.draftRevision, 5)
    }
    @MainActor func testReceiptClearsMatchingAssistantDraftWithoutTouchingConversationDraft() async throws {
        let (model, store) = try fixture()
        model.draft = "other conversation"; model.assistantDraft = " assistant message \n"; model.assistantDraftRevision = 3
        let scope = model.assistantScope
        try await store.saveDraft(model.assistantDraft, scope: scope, revision: 3)
        let entry = OutboxEntry(computer: "c", scope: scope, action: WireAction("assistant/send"), draft: model.assistantDraft, draftRevision: 3)
        try await model.acknowledgeDraft(entry)
        XCTAssertEqual(model.assistantDraft, ""); XCTAssertEqual(model.draft, "other conversation")
    }
    @MainActor func testQueuedEventIncludedInSnapshotDoesNotAppendTwice() async throws {
        let (model, _) = try fixture()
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
