import XCTest
@testable import PocketCore

final class StashRecoveryTests: XCTestCase {
    func testAttachmentOnlyNoteHasWritableFieldsBeforeAndAfterWithoutChangingStoredBody() {
        let body = "![photo](1/p.png)"
        let fields = StashEditorText.fields(body)
        XCTAssertEqual(fields.map(\.kind), [.prose, .attachment, .prose])
        XCTAssertEqual(Set(fields.map(\.id)).count, 3)
        let before = StashEditorText.edit(body, field: fields[0], text: "caption", selection: NSRange(location: 7, length: 0))
        XCTAssertEqual(before.body, "caption\n" + body); XCTAssertEqual(before.selection.location, 7)
        let after = StashEditorText.edit(body, field: fields[2], text: "after", selection: NSRange(location: 5, length: 0))
        XCTAssertEqual(after.body, body + "\nafter"); XCTAssertEqual(after.selection.location, after.body.utf16.count)
    }
    func testAdjacentAttachmentsKeepAnInsertionPointBetweenThem() {
        let body = "![one](1/a.png)\n[two](1/b.pdf)"
        let fields = StashEditorText.fields(body)
        XCTAssertEqual(fields.map(\.kind), [.prose, .attachment, .prose, .attachment, .prose])
        let edit = StashEditorText.edit(body, field: fields[2], text: "between", selection: NSRange(location: 7, length: 0))
        XCTAssertEqual(edit.body, "![one](1/a.png)\nbetween\n[two](1/b.pdf)")
        let typed = StashEditorText.fields(edit.body).first { $0.kind == .prose && $0.text == "between" }
        XCTAssertEqual(typed?.localSelection(edit.selection), NSRange(location: 7, length: 0))
    }
    func testAcceptedRecordingCanBeLinkedAfterReloadWithoutCopyingAnotherAsset() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try PocketStore(root: root)
        let note = try await store.createNote(body: "keep this text")
        var recovery = StashCaptureRecovery(); recovery.accept(note)
        let bytes = Data([1, 2, 3, 4])
        let marker = try await store.addAttachment(noteID: note.id, name: "recording.m4a", data: bytes, isImage: false)
        recovery.acceptAsset(id: "recording", marker: marker)
        // The attachment was accepted; the process stopped before saveNote.
        let restored = try JSONDecoder().decode(StashCaptureRecovery.self, from: JSONEncoder().encode(recovery))
        let reopened = try PocketStore(root: root)
        let before = try await reopened.notes()[0]
        try await reopened.saveNote(restored.merging(into: before))
        let after = try await reopened.notes()[0]
        try await reopened.saveNote(restored.merging(into: after))
        let notes = try await reopened.notes()
        XCTAssertEqual(notes.count, 1); XCTAssertEqual(notes[0].attachments.count, 1)
        let url = try await reopened.assetURL(notes[0].attachments[0].path)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).count, 1)
        XCTAssertTrue(notes[0].body.hasPrefix("keep this text"))
    }

    func testRetryKeepsAcceptedAssetWhenNoteWriteFailed() throws {
        var recovery = StashCaptureRecovery()
        recovery.accept(StashNote(id: 7, body: "shared text"))
        recovery.acceptAsset(id: "photo", marker: "![photo](7/one.png)")
        // The file write succeeded, but saving the note body did not. Restore the checkpoint.
        recovery = try JSONDecoder().decode(StashCaptureRecovery.self, from: JSONEncoder().encode(recovery))
        XCTAssertEqual(recovery.noteID, 7)
        XCTAssertEqual(recovery.marker(for: "photo"), "![photo](7/one.png)")
        let first = recovery.merging(into: StashNote(id: 7, body: "shared text\nuser's addition"))
        let retry = recovery.merging(into: first)
        XCTAssertEqual(first.body, retry.body)
        XCTAssertTrue(retry.body.contains("user's addition"))
        XCTAssertEqual(retry.attachments.count, 1)
    }

    func testRetryAddsOnlyNewlyReadInputsWithoutDuplicatingText() {
        var recovery = StashCaptureRecovery()
        recovery.accept(StashNote(id: 2, body: "first"))
        var note = recovery.merging(into: StashNote(id: 2, body: "first"), additionalText: "second")
        recovery.acceptText("second")
        note = recovery.merging(into: note, additionalText: "second")
        XCTAssertEqual(note.body, "first\n\nsecond")
    }

    func testSixtyElapsedRemindersDoNotStarveTheRest() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let notes = (1...75).map { id -> StashNote in
            var note = StashNote(id: id, body: "reminder \(id)")
            note.remind = now.addingTimeInterval(Double(id - 100)); return note
        }
        let all = StashReminderPlan.candidates(notes: notes)
        let scheduled = Dictionary(uniqueKeysWithValues: all.prefix(60).map { ($0.id, $0.signature) })
        let plan = StashReminderPlan(notes: notes, now: now, pending: [:], scheduled: scheduled, notified: [:])
        XCTAssertEqual(plan.selected.count, 15)
        XCTAssertEqual(plan.selected.first?.noteID, 61)
        XCTAssertEqual(plan.deferredCount, 0)
    }

    func testPendingOverdueRequestsKeepTheirSlotUntilDelivery() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let notes = (1...65).map { id -> StashNote in
            var note = StashNote(id: id, body: "reminder \(id)"); note.remind = now; return note
        }
        let first = StashReminderPlan(notes: notes, now: now, pending: [:], scheduled: [:], notified: [:])
        let accepted = Dictionary(uniqueKeysWithValues: first.selected.map { ($0.id, $0.signature) })
        let pending = StashReminderPlan(notes: notes, now: now, pending: accepted, scheduled: accepted, notified: [:])
        XCTAssertEqual(pending.selected.map(\.id), first.selected.map(\.id))
        XCTAssertEqual(pending.deferredCount, 5)
        let rolled = StashReminderPlan(notes: notes, now: now.addingTimeInterval(2), pending: [:], scheduled: accepted, notified: [:])
        XCTAssertEqual(rolled.selected.count, 5)
    }

    func testChangedReminderReentersQueueAndOtherNotificationsReserveRoom() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        var note = StashNote(id: 1, body: "later"); note.remind = now
        let old = StashReminderPlan.candidates(notes: [note])[0]
        note.remind = now.addingTimeInterval(3600)
        let plan = StashReminderPlan(notes: [note], now: now, pending: [:], scheduled: [old.id: old.signature], notified: [old.id: old.signature], capacity: 1)
        XCTAssertEqual(plan.selected.count, 1)
        XCTAssertNotEqual(plan.selected[0].signature, old.signature)
        let full = StashReminderPlan(notes: [note], now: now, pending: [:], scheduled: [:], notified: [:], capacity: 0)
        XCTAssertTrue(full.selected.isEmpty); XCTAssertEqual(full.deferredCount, 1)
    }

    func testDictationInsertsAtUnicodeCaretWithoutReplacingSelectionOrNewTyping() {
        let anchor = StashInsertionAnchor(text: "买🍎，回家", utf16Offset: 3)
        let result = anchor.inserting("和牛奶", into: "先买🍎，回家")
        XCTAssertEqual(result.text, "先买🍎和牛奶，回家")
        XCTAssertEqual(result.utf16Offset, 7)
    }

    func testRemovedInsertionRegionPreservesCurrentText() {
        let anchor = StashInsertionAnchor(text: "before selected after", utf16Offset: 10)
        let result = anchor.inserting("heard", into: "before after")
        XCTAssertEqual(result.text.replacingOccurrences(of: "heard", with: ""), "before after")
    }

    func testCaretFollowsInsertedWordsWithoutDroppingTheExistingSuffix() {
        let anchor = StashInsertionAnchor(text: "before after", utf16Offset: 7)
        let result = anchor.inserting("", into: "before heard after")
        XCTAssertEqual(result.text, "before heard after")
        XCTAssertEqual(result.utf16Offset, 13)
    }

    func testInsertionDoesNotSplitCombiningCharacter() {
        let text = "Cafe\u{301} noir"
        let result = StashInsertionAnchor(text: text, utf16Offset: 4).inserting("X", into: text)
        XCTAssertEqual(result.text, "CafXe\u{301} noir")
        XCTAssertEqual(result.text.replacingOccurrences(of: "X", with: ""), text)
        XCTAssertEqual(result.utf16Offset, 4)
    }

    func testInsertionDoesNotSplitEmojiModifierOrZWJSequence() {
        let text = "A👩🏽‍💻B"
        for offset in [2, 3, 4, 5, 6, 7] {
            let result = StashInsertionAnchor(text: text, utf16Offset: offset).inserting("X", into: text)
            XCTAssertEqual(result.text, "AX👩🏽‍💻B", "UTF-16 offset \(offset)")
            XCTAssertEqual(result.utf16Offset, 2)
        }
    }

    func testCaretAfterInsertionDoesNotRestInsideNewCombinedCharacter() {
        let text = "\u{301} tail"
        let result = StashInsertionAnchor(text: text, utf16Offset: 0).inserting("e", into: text)
        XCTAssertEqual(result.text, "e\u{301} tail")
        XCTAssertEqual(result.utf16Offset, 2)
    }

    func testProseEnterKeepsOneFieldAndTheSuffixAtItsCaret() {
        let before = "alpha omega\nsecond paragraph\n- [ ] todo"
        let field = StashEditorText.fields(before)[0]
        let edit = StashEditorText.edit(before, field: field, text: "alpha \nomega\nsecond paragraph", selection: NSRange(location: 7, length: 0))
        let after = StashEditorText.fields(edit.body)
        XCTAssertEqual(after[0].id, field.id)
        XCTAssertEqual(after[0].text, "alpha \nomega\nsecond paragraph")
        XCTAssertEqual(edit.selection.location, 7)
        XCTAssertEqual(after.count, 2)
        XCTAssertEqual(after[1].text, "todo")
    }

    func testTaskContinuationTargetsNewWordsAndRetainsFirstReminder() {
        let before = "intro\n* [x] alpha omega ⏰ 2026-12-01 09:00\nlast paragraph"
        let field = StashEditorText.fields(before)[1]
        let edit = StashEditorText.edit(before, field: field, text: "alpha \nomega", selection: NSRange(location: 7, length: 0))
        XCTAssertEqual(edit.body, "intro\n* [x] alpha  ⏰ 2026-12-01 09:00\n* [ ] omega\nlast paragraph")
        let fields = StashEditorText.fields(edit.body)
        let target = fields.first { $0.contains(edit.selection.location) }
        XCTAssertEqual(target?.text, "omega")
        XCTAssertEqual(target?.localSelection(edit.selection), NSRange(location: 0, length: 0))
        XCTAssertEqual(StashText.tasks(edit.body).map(\.done), [true, false])
        XCTAssertNotNil(StashText.tasks(edit.body)[0].due)
        XCTAssertNil(StashText.tasks(edit.body)[1].due)
    }

    func testTaskContinuationMapsPastedMultilineCaretAndSelectedSuffix() {
        let before = "- [ ] one"
        let field = StashEditorText.fields(before)[0]
        let edit = StashEditorText.edit(before, field: field, text: "one\ntwo\nthree", selection: NSRange(location: 8, length: 5))
        XCTAssertEqual(edit.body, "- [ ] one\n- [ ] two\n- [ ] three")
        let target = StashEditorText.fields(edit.body).last!
        XCTAssertEqual(target.localSelection(edit.selection), NSRange(location: 0, length: 5))
    }

    func testEnterOnEmptyTaskExitsListAtProseCaret() {
        let before = "- [ ] "
        let edit = StashEditorText.edit(before, field: StashEditorText.fields(before)[0], text: "\n", selection: NSRange(location: 1, length: 0))
        XCTAssertEqual(edit.body, "")
        XCTAssertEqual(edit.selection, NSRange(location: 0, length: 0))
        XCTAssertEqual(StashEditorText.fields(edit.body)[0].kind, .prose)
    }
}
