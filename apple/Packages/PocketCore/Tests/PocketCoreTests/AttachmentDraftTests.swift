import XCTest
@testable import PocketCore

final class AttachmentDraftTests: XCTestCase {
    private func fixture() throws -> PocketStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root)
        removeAfterClosing(store, root: root)
        return store
    }
    private func image(_ id: String) -> DraftAttachment {
        DraftAttachment(id: id, input: ["type": "pocketImage", "attachmentId": "remote-image"], name: "photo.png")
    }
    func testAcceptedImageOnlySendStaysRemovedAfterStaleSave() async throws {
        let store = try fixture(), sent = image("sent")
        var before = AttachmentDraft(items: [sent], revision: 4)
        try await store.saveAttachmentDraft(before, scope: "chat")
        try await store.consumeAttachments(scope: "chat", ids: [sent.id])
        // A save already on its way before acknowledgement must not revive it,
        // even if unrelated UI work gave that save a newer revision.
        before.revision = 5
        try await store.saveAttachmentDraft(before, scope: "chat")
        let after = try await store.readAttachmentDraft(scope: "chat")
        XCTAssertTrue(after.items.isEmpty)
        XCTAssertEqual(after.consumed, [sent.id])
    }
    func testReceiptRemovesOnlyOriginalIdentityAndKeepsIdenticalNewAttachment() async throws {
        let store = try fixture(), sent = image("sent"), added = image("new")
        try await store.saveAttachmentDraft(AttachmentDraft(items: [sent, added], revision: 6), scope: "chat")
        try await store.consumeAttachments(scope: "chat", ids: [sent.id])
        let after = try await store.readAttachmentDraft(scope: "chat")
        XCTAssertEqual(after.items, [added])
        try await store.consumeAttachments(scope: "chat", ids: [sent.id])
        let repeated = try await store.readAttachmentDraft(scope: "chat")
        XCTAssertEqual(repeated, after)
    }
    func testOlderSaveCannotReplaceNewerAttachmentChoice() async throws {
        let store = try fixture()
        try await store.saveAttachmentDraft(AttachmentDraft(items: [image("new")], revision: 8), scope: "chat")
        try await store.saveAttachmentDraft(AttachmentDraft(items: [image("old")], revision: 7), scope: "chat")
        let after = try await store.readAttachmentDraft(scope: "chat")
        XCTAssertEqual(after.items.map(\.id), ["new"])
    }
    func testLegacyDraftMigrationKeepsStableIdentitiesAndScope() async throws {
        let store = try fixture()
        try await store.put([image("ignored").input], bucket: "attachments", key: "chat")
        try await store.put(["photo.png"], bucket: "attachmentNames", key: "chat")
        let first = try await store.readAttachmentDraft(scope: "chat")
        let again = try await store.readAttachmentDraft(scope: "chat")
        XCTAssertEqual(first, again); XCTAssertEqual(first.items.first?.name, "photo.png")
        try await store.consumeAttachments(scope: "another-chat", ids: Set(first.items.map(\.id)))
        let kept = try await store.readAttachmentDraft(scope: "chat")
        XCTAssertEqual(kept, first)
    }
    func testOutboxPersistsAttachmentIdentityEvenWithoutText() throws {
        let entry = OutboxEntry(computer: "computer", scope: "chat", action: WireAction("codex/request"), attachmentIDs: ["one"])
        let restored = try JSONDecoder().decode(OutboxEntry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(restored.attachmentIDs, ["one"]); XCTAssertEqual(restored.draft, "")
        let legacy = Data(#"{"id":"legacy","computer":"c","scope":"s","method":"codex/request","params":{},"draft":"","state":"unknown","created":0}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(OutboxEntry.self, from: legacy).attachmentIDs)
    }
    func testAtomicImportPreservesStoredSelectionAndCannotReviveRemovedIdentity() async throws {
        let store = try fixture(), saved = image("existing"), imported = image("new")
        try await store.saveAttachmentDraft(AttachmentDraft(items: [saved], revision: 8), scope: "chat")
        let merged = try await store.insertAttachment(imported, scope: "chat")
        XCTAssertEqual(merged.items, [saved, imported]); XCTAssertEqual(merged.revision, 9)
        try await store.consumeAttachments(scope: "chat", ids: [imported.id])
        let late = try await store.insertAttachment(imported, scope: "chat")
        XCTAssertEqual(late.items, [saved])
    }
    func testOfflineReopenConsumesAcceptedReceiptButRetainsUnknownAttachment() async throws {
        let store = try fixture(), sent = image("sent"), uncertain = image("unknown")
        try await store.saveAttachmentDraft(AttachmentDraft(items: [sent, uncertain], revision: 1), scope: "chat")
        let accepted = OutboxEntry(computer: "c", scope: "chat", action: WireAction("codex/request"), attachmentIDs: [sent.id])
        let unknown = OutboxEntry(computer: "c", scope: "chat", action: WireAction("codex/request"), attachmentIDs: [uncertain.id])
        try await store.enqueue(accepted); try await store.enqueue(unknown)
        try await store.settle(accepted.id, state: .accepted)
        try await store.settle(unknown.id, state: .unknown)
        // No acknowledgeDraft, network call or dispatch occurs after the crash.
        let restored = try await store.readAttachmentDraft(scope: "chat")
        XCTAssertEqual(restored.items, [uncertain])
        let journal = try await store.entry(unknown.id)
        XCTAssertEqual(journal?.state, .unknown)
    }
}
