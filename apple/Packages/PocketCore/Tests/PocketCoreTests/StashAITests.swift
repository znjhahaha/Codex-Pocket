import XCTest
@testable import PocketCore

final class StashAITests: XCTestCase {
    func testPolishUsesUTF16SelectionAndKeepsSurroundingText() {
        let note = StashNote(id: 1, body: "开头🙂待润色的内容\n结尾")
        let selection = (note.body as NSString).range(of: "待润色的内容")
        let job = StashAIJob(note: note, action: .polish, selection: selection)
        XCTAssertEqual(job.start, 4); XCTAssertEqual(job.text, "待润色的内容")
        guard case let .applied(before, after) = StashAI.evaluate(job, result: "清楚的内容", latest: note) else { return XCTFail("expected polish") }
        XCTAssertEqual(before, note); XCTAssertEqual(after.body, "开头🙂清楚的内容\n结尾")
        XCTAssertNotNil(after.textRevision)
        XCTAssertNil(StashAIJob(note: note, action: .clarify, selection: selection).start)
    }
    func testTitleAndRevertedEditsInvalidateJobsButMetadataDoesNot() {
        let note = StashNote(id: 1, body: "original")
        let job = StashAIJob(note: note, action: .polish)
        var changed = note; changed.body = "other"; changed.body = "original"
        XCTAssertEqual(StashAI.evaluate(job, result: "polished", latest: changed), .failed(StashAI.stale))
        changed = note; changed.explicitTitle = "title"
        XCTAssertEqual(StashAI.evaluate(job, result: "polished", latest: changed), .failed(StashAI.stale))
        changed = note; changed.pinned = true; changed.project = "/project"
        guard case let .applied(_, after) = StashAI.evaluate(job, result: "polished", latest: changed) else { return XCTFail("metadata must not invalidate") }
        XCTAssertTrue(after.pinned); XCTAssertEqual(after.project, "/project")
    }
    func testPolishLimitsExpansionAndRetainsEveryLiteralImageMarker() {
        let note = StashNote(id: 1, body: "a")
        let job = StashAIJob(note: note, action: .polish)
        guard case .applied = StashAI.evaluate(job, result: String(repeating: "x", count: 41), latest: note) else { return XCTFail("41 UTF16 units permitted") }
        XCTAssertEqual(StashAI.evaluate(job, result: String(repeating: "x", count: 42), latest: note), .failed("结果比原文长太多，像是扩写，没有采用"))
        let marker = "![图](1/image.png)"
        XCTAssertFalse(StashAI.keepsImages(marker + marker, marker))
        XCTAssertFalse(StashAI.keepsImages(marker, "![改名](1/image.png)"))
        XCTAssertTrue(StashAI.keepsImages(marker + marker, "文字" + marker + marker))
    }
    func testClarifyRetriesMissingImagesOnlyOnceAndPreservesProgress() {
        var note = StashNote(id: 1, body: "需求\n![图](1/image.png)")
        let job = StashAIJob(note: note, action: .clarify)
        guard case let .retry(retry) = StashAI.evaluate(job, result: "需求", latest: note) else { return XCTFail("first missing image retries") }
        XCTAssertNotEqual(job.id, retry.id); XCTAssertEqual(retry.attempt, 1)
        XCTAssertEqual(StashAI.evaluate(retry, result: "需求", latest: note), .failed("整理后的正文丢了图片，没有采用"))
        guard case let .applied(_, ready) = StashAI.evaluate(job, result: "清楚的需求\n![图](1/image.png)", latest: note) else { return XCTFail("expected result") }
        XCTAssertEqual(ready.status, "ready")
        note.status = "doing"
        guard case let .applied(_, doing) = StashAI.evaluate(job, result: "清楚的需求\n![图](1/image.png)", latest: note) else { return XCTFail("expected result") }
        XCTAssertEqual(doing.status, "doing")
    }
    func testTitleChangesOnlyTitleAndCountsUTF16Units() {
        let note = StashNote(id: 1, body: "正文")
        guard case let .applied(_, after) = StashAI.evaluate(StashAIJob(note: note, action: .title), result: " #“" + String(repeating: "🙂", count: 24) + "”\n忽略第二行", latest: note) else { return XCTFail("expected title") }
        XCTAssertEqual(after.body, note.body); XCTAssertEqual(after.explicitTitle?.utf16.count, 40)
        XCTAssertEqual(after.explicitTitle, String(repeating: "🙂", count: 20))
    }
    func testOldNotesDecodeWithoutRevisionAndIdenticalAssignmentsKeepRevision() throws {
        let data = Data(#"{"id":1,"body":"old","created":0,"updated":0,"pinned":false,"done":false}"#.utf8)
        var note = try JSONDecoder().decode(StashNote.self, from: data)
        XCTAssertNil(note.textRevision)
        let job = StashAIJob(note: note, action: .title)
        note.explicitTitle = ""; XCTAssertNil(note.textRevision); XCTAssertTrue(job.matches(note))
        note.body = "old"; XCTAssertNil(note.textRevision)
        note.body = "new"; let revision = note.textRevision
        note.body = "new"; XCTAssertEqual(note.textRevision, revision)
        let restored = try JSONDecoder().decode(StashNote.self, from: JSONEncoder().encode(note))
        XCTAssertEqual(restored.textRevision, revision)
    }
    func testQueueDedupRestartCancelStaleApplyAndUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root)
        addTeardownBlock { try await store.close(); try FileManager.default.removeItem(at: root) }
        let note = try await store.createNote(body: "original")
        let job = StashAIJob(note: note, action: .polish)
        let first = try await store.enqueueStashAI(job)
        let duplicate = try await store.enqueueStashAI(StashAIJob(note: note, action: .polish))
        XCTAssertTrue(first); XCTAssertFalse(duplicate)
        let reopened = try PocketStore(root: root)
        let persisted = try await reopened.stashAIJobs(); XCTAssertEqual(persisted, [job])
        try await reopened.close()
        try await store.removeStashAI(job.id)
        let cancelled = try await store.applyStashAI(job, result: "new")
        XCTAssertEqual(cancelled, .unchanged)
        _ = try await store.enqueueStashAI(job)
        var edited = note; edited.body = "typed meanwhile"; try await store.saveNote(edited)
        let stale = try await store.applyStashAI(job, result: "new")
        XCTAssertEqual(stale, .failed(StashAI.stale))
        let newJob = StashAIJob(note: edited, action: .polish)
        _ = try await store.enqueueStashAI(newJob)
        let applied = try await store.applyStashAI(newJob, result: "polished")
        guard case let .applied(before, after) = applied else { return XCTFail("expected application") }
        let record = try XCTUnwrap(StashAIUndo(before: before, after: after))
        let undone = try await store.undoStashAI(record)
        XCTAssertEqual(undone?.body, "typed meanwhile")
        let remaining = try await store.stashAIJobs(); XCTAssertTrue(remaining.isEmpty)
    }
    func testRuntimeNeverUsesAssistantPrivateHost() {
        let desktop = Runtime(["id": "desktop", "source": "desktop", "online": true])
        let cli = Runtime(["id": "cli", "source": "cli", "online": true, "capabilities": ["model/list"]])
        let privateHost = Runtime(["id": "private", "source": "cli", "online": true, "role": ["kind": "managedHost"]])
        let auxiliary = Runtime(["id": "aux", "source": "desktop", "online": true, "role": ["kind": "desktopAuxiliary"]])
        XCTAssertEqual(StashAI.runtime([privateHost, auxiliary, desktop, cli], capabilities: [])?.id, "cli")
        XCTAssertEqual(StashAI.runtime([desktop, cli], capabilities: [], method: "model/list")?.id, "cli")
        XCTAssertNil(StashAI.runtime([privateHost, auxiliary], capabilities: ["model/list"]))
    }
    func testUnsavedEditorChangeRejectsResultAndRetryIsDurable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root)
        addTeardownBlock { try await store.close(); try FileManager.default.removeItem(at: root) }
        let note = try await store.createNote(body: "original ![图](1/image.png)")
        let job = StashAIJob(note: note, action: .clarify)
        _ = try await store.enqueueStashAI(job)
        let invalidated = try await store.applyStashAI(job, result: "replacement ![图](1/image.png)", invalidated: true)
        XCTAssertEqual(invalidated, .failed(StashAI.stale))
        let unchanged = try await store.notes().first { $0.id == note.id }
        XCTAssertEqual(unchanged?.body, note.body)
        _ = try await store.enqueueStashAI(job)
        guard case let .retry(retry) = try await store.applyStashAI(job, result: "missing image") else { return XCTFail("retry") }
        let queued = try await store.stashAIJobs(); XCTAssertEqual(queued, [retry])
        let second = try await store.applyStashAI(retry, result: "still missing")
        XCTAssertEqual(second, .failed("整理后的正文丢了图片，没有采用"))
        let finished = try await store.stashAIJobs(); XCTAssertTrue(finished.isEmpty)
    }

    func testUndoRequiresPostAIRevisionAndCannotBeAppliedTwice() async throws {
        let (store, before, after) = try await undoFixture()
        let record = try XCTUnwrap(StashAIUndo(before: before, after: after))
        let undone = try await store.undoStashAI(record)
        XCTAssertEqual(undone?.body, before.body)
        XCTAssertNotEqual(undone?.textRevision, after.textRevision)
        let repeated = try await store.undoStashAI(record)
        XCTAssertNil(repeated)
        let saved = try await store.notes().first { $0.id == before.id }
        XCTAssertEqual(saved, undone)
    }

    func testUndoRejectsManualBodyTitleAndRevertedTextEdits() async throws {
        for edit in 0..<3 {
            let (store, before, after) = try await undoFixture()
            let record = try XCTUnwrap(StashAIUndo(before: before, after: after))
            var current = after
            switch edit {
            case 0: current.body = "my later words"
            case 1: current.explicitTitle = "my later title"
            default: current.body = "intermediate edit"; current.body = after.body
            }
            try await store.saveNote(current)
            let rejected = try await store.undoStashAI(record)
            XCTAssertNil(rejected, "edit \(edit) must invalidate the old undo")
            let saved = try await store.notes().first { $0.id == before.id }
            XCTAssertEqual(saved, current)
        }
    }

    func testUndoSeesVersionWrittenThroughAnotherStoreConnection() async throws {
        let (store, before, after) = try await undoFixture()
        let record = try XCTUnwrap(StashAIUndo(before: before, after: after))
        let root = await store.root
        let other = try PocketStore(root: root)
        var concurrent = after; concurrent.body = "words from another editor"
        try await other.saveNote(concurrent)
        try await other.close()
        let rejected = try await store.undoStashAI(record)
        XCTAssertNil(rejected)
        let saved = try await store.notes().first { $0.id == before.id }
        XCTAssertEqual(saved, concurrent)
    }

    func testUndoDoesNotUseAnOldRecordForANewerAIRewrite() async throws {
        let (store, before, after) = try await undoFixture()
        let old = try XCTUnwrap(StashAIUndo(before: before, after: after))
        let job = StashAIJob(note: after, action: .polish)
        _ = try await store.enqueueStashAI(job)
        guard case let .applied(_, newer) = try await store.applyStashAI(job, result: "newer AI words") else { return XCTFail("second rewrite") }
        let stale = try await store.undoStashAI(old); XCTAssertNil(stale)
        let current = try XCTUnwrap(StashAIUndo(before: after, after: newer))
        let undone = try await store.undoStashAI(current)
        XCTAssertEqual(undone?.body, after.body)
    }

    func testUnsavedEditPermanentlyDiscardsUndoAndAIAdoptionKeepsIt() throws {
        let before = StashNote(id: 1, body: "original")
        var after = before; after.body = "AI words"
        var history = StashAIUndoHistory(); history.remember(before: before, after: after)
        history.edited(1, body: after.body, title: "")
        XCTAssertNotNil(history[1], "adopting an AI result is not a manual edit")
        history.edited(1, body: "typing before autosave", title: "")
        XCTAssertNil(history[1])
        history.edited(1, body: after.body, title: "")
        XCTAssertNil(history[1], "typing the former words again must not resurrect an old undo")
        history.remember(before: before, after: after)
        history.edited(1, body: after.body, title: "new title")
        XCTAssertNil(history[1])
    }

    func testUndoHistoryPrunesChangedVersionsAndOldCompletionKeepsNewRecord() throws {
        let before = StashNote(id: 1, body: "original")
        var after = before; after.body = "AI words"
        var history = StashAIUndoHistory(); history.remember(before: before, after: after)
        let old = try XCTUnwrap(history[1])
        var concurrent = after; concurrent.body = "edit"; concurrent.body = after.body
        history.reconcile([concurrent]); XCTAssertNil(history[1])
        var newer = after; newer.body = "newer AI words"
        history.remember(before: after, after: newer)
        history.discard(old)
        XCTAssertEqual(history[1]?.expected, newer)
        history.reconcile([]); XCTAssertNil(history[1], "deleting a note also discards undo")
    }

    func testConditionalSaveRejectsOtherConnectionBodyAndMetadataChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root), other = try PocketStore(root: root)
        addTeardownBlock {
            try await other.close(); try await store.close()
            try FileManager.default.removeItem(at: root)
        }
        for changesBody in [true, false] {
            let expected = try await store.createNote(body: "original words")
            var proposed = expected; proposed.body = "AI replacement"
            var concurrent = expected
            if changesBody { concurrent.body = "words from another editor" }
            else { concurrent.pinned = true; concurrent.project = "/other-project"; concurrent.status = "doing" }
            try await other.saveNote(concurrent)

            let accepted = try await store.saveNote(proposed, ifCurrent: expected)
            XCTAssertFalse(accepted, changesBody ? "stale body must be rejected" : "metadata-only changes must also be rejected")
            let preserved = try await store.notes().first { $0.id == expected.id }
            XCTAssertEqual(preserved, concurrent)

            // A rejected comparison releases the transaction, and a new exact
            // snapshot can be saved without erasing its metadata.
            var refreshed = concurrent; refreshed.body = "replacement from current version"
            let saved = try await store.saveNote(refreshed, ifCurrent: concurrent)
            XCTAssertTrue(saved)
            let observed = try await other.notes().first { $0.id == expected.id }
            XCTAssertEqual(observed, refreshed)
        }
    }

    private func undoFixture() async throws -> (PocketStore, StashNote, StashNote) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root)
        addTeardownBlock { try await store.close(); try FileManager.default.removeItem(at: root) }
        let before = try await store.createNote(body: "original words")
        let job = StashAIJob(note: before, action: .polish)
        _ = try await store.enqueueStashAI(job)
        guard case let .applied(_, after) = try await store.applyStashAI(job, result: "AI words") else { throw PocketError.storage("test_rewrite") }
        return (store, before, after)
    }
}
