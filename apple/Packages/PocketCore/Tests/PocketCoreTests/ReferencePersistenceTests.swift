import XCTest
@testable import PocketCore

final class ReferencePersistenceTests: XCTestCase {
    func testOldReceiptWithoutRevisionDoesNotClearNewIdenticalDraftOnRead() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root); removeAfterClosing(store, root: root)
        let entry = OutboxEntry(computer: "c", scope: "s", action: WireAction("codex/request"), draft: "same words")
        try await store.enqueue(entry); _ = try await store.claim(entry.id)
        try await store.settle(entry.id, state: .accepted)
        try await store.saveDraft("same words", scope: "s", revision: 12)
        let saved = try await store.readDraft(scope: "s")
        XCTAssertEqual(saved.text, "same words"); XCTAssertEqual(saved.revision, 12)
    }
    func testTextSpansAndRevisionShareSnapshotAndLateSaveCannotResurrectReceipt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root); removeAfterClosing(store, root: root)
        let scope = ReferenceScope(key: ThreadKey(computer: "c", store: "s", thread: "t"), runtime: "r", cwd: "/project")
        let chosen = try ReferenceDraft().inserting(XCTUnwrap(CatalogReference(["type": "mention", "name": "tools", "path": "plugin://verified/tools"])), scope: scope)
        try await store.saveDraft(chosen.text, scope: "s", revision: 7, references: chosen.spans)
        let before = try await store.readDraft(scope: "s")
        XCTAssertEqual(before.references, chosen.spans); XCTAssertEqual(before.revision, 7)
        let entry = OutboxEntry(computer: "c", scope: "s", action: WireAction("codex/request"), draft: chosen.text, draftRevision: 7)
        try await store.enqueue(entry); _ = try await store.claim(entry.id)
        try await store.settle(entry.id, state: .unknown)
        let uncertain = try await store.readDraft(scope: "s")
        XCTAssertEqual(uncertain, before)
        try await store.settle(entry.id, state: .accepted)
        // Reopen after the receipt was persisted but before UI cleanup ran.
        let accepted = try await store.readDraft(scope: "s")
        XCTAssertEqual(accepted, DraftSnapshot(revision: 8))
        try await store.saveDraft(chosen.text, scope: "s", revision: 7, references: chosen.spans)
        let late = try await store.readDraft(scope: "s"); XCTAssertEqual(late, accepted)
    }
    func testReceiptPreservesSameTextAndNewSelectionAtNewRevisionAndOldDraftsLoad() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root); removeAfterClosing(store, root: root)
        try await store.put("old text", bucket: "draft", key: "legacy")
        let legacy = try await store.readDraft(scope: "legacy")
        XCTAssertEqual(legacy, DraftSnapshot(text: "old text"))
        let scope = ReferenceScope(key: ThreadKey(computer: "c", store: "s", thread: "t"), runtime: "r", cwd: "/project")
        let selected = try ReferenceDraft().inserting(XCTUnwrap(CatalogReference(["type": "skill", "name": "review", "path": "/skills/review"])), scope: scope)
        try await store.saveDraft(selected.text, scope: "s", revision: 9, references: selected.spans)
        _ = try await store.consumeDraft(scope: "s", sent: selected.text, revision: 8)
        let kept = try await store.readDraft(scope: "s"); XCTAssertEqual(kept.references, selected.spans)
        try await store.saveDraft("plain", scope: "s", revision: 10)
        let plain = try await store.readDraft(scope: "s"); XCTAssertTrue(plain.references.isEmpty)
    }
}
