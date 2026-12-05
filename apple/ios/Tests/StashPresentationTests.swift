import XCTest
import PocketCore
@testable import CodexPocket

final class StashPresentationTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(identifier: "Asia/Shanghai")!; return value
    }
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    func testEditingAnOldNoteDoesNotMoveItToToday() {
        let now = date("2026-12-05T16:01:00Z")
        var old = StashNote(id: 1, body: "Old", created: date("2026-11-25T06:00:00Z"), updated: now)
        let recent = StashNote(id: 2, body: "Recent", created: now, updated: now)
        XCTAssertEqual(StashPresentation.groups([old, recent], now: now, calendar: calendar).map(\.0), ["今天", "更早"])
        old.pinned = true
        XCTAssertEqual(StashPresentation.groups([recent, old], now: now, calendar: calendar).map(\.0), ["置顶", "今天"])
    }
    func testLocalMidnightAndSevenDayBoundary() {
        let now = date("2026-12-05T16:01:00Z")
        XCTAssertEqual(StashPresentation.day(date("2026-12-05T15:59:00Z"), now: now, calendar: calendar), "昨天")
        XCTAssertEqual(StashPresentation.day(date("2026-11-29T16:02:00Z"), now: now, calendar: calendar), "近 7 天")
        XCTAssertEqual(StashPresentation.day(date("2026-11-29T15:59:00Z"), now: now, calendar: calendar), "更早")
    }
    func testTaskFilterRetainsOriginalLineNumbersAndProseHasNoDuplicatedTask() {
        let note = StashNote(id: 1, body: "Heading\n- [x] Finished\n- [ ] Left\n[voice](1/voice.m4a)")
        XCTAssertEqual(StashPresentation.listedTasks(note, openOnly: true).map(\.line), [2])
        XCTAssertEqual(StashPresentation.prose(note), "Heading")
        XCTAssertEqual(StashPresentation.prose(StashNote(id: 2, body: "- [ ] One\n- [ ] Two")), "")
    }
    func testTagCompletionStopsAfterWhitespaceAndRanksFrequency() {
        XCTAssertEqual(StashPresentation.tagQuery("想法\n#项目"), "项目")
        XCTAssertEqual(StashPresentation.tagQuery("#"), "")
        XCTAssertNil(StashPresentation.tagQuery("#项目 ")); XCTAssertNil(StashPresentation.tagQuery("abc#项目"))
        let notes = [StashNote(id: 1, body: "#Pocket #Plan"), StashNote(id: 2, body: "#Pocket")]
        XCTAssertEqual(StashPresentation.tagOptions(notes, query: "p"), ["Pocket", "Plan"])
        XCTAssertEqual(StashPresentation.tagOptions(notes, query: "pocket"), [])
    }
    func testRemovingAttachmentPreservesWordsAndOtherReferences() {
        let body = "Before\n![image](1/image.png)\nAfter\n[voice](1/voice.m4a)"
        XCTAssertEqual(StashPresentation.removingAttachment("1/image.png", from: body), "Before\nAfter\n[voice](1/voice.m4a)")
        XCTAssertEqual(StashPresentation.removingAttachment("1/voice.m4a", from: body), "Before\n![image](1/image.png)\nAfter")
        XCTAssertEqual(StashPresentation.removingAttachment("1/missing.pdf", from: body), body)
        XCTAssertEqual(StashPresentation.removingAttachment("1/image.png", from: "![image](1/image.png)"), "")
        XCTAssertEqual(StashPresentation.removingAttachment("1/file.pdf", from: "Read [file](1/file.pdf) here\n[file](1/file.pdf)\nKeep"), "Read [file](1/file.pdf) here\nKeep")
    }
    func testReminderEveningCutoffAndMondayDoNotOfferDuplicateDays() {
        let before = date("2026-12-05T11:29:00Z"), cutoff = date("2026-12-05T11:30:00Z")
        XCTAssertTrue(StashReminderPresentation.choices(now: before, calendar: calendar).map(\.0).contains("今晚 20:00"))
        XCTAssertFalse(StashReminderPresentation.choices(now: cutoff, calendar: calendar).map(\.0).contains("今晚 20:00"))
        XCTAssertFalse(StashReminderPresentation.choices(now: cutoff, calendar: calendar).map(\.0).contains("下周一 9:00"))
        XCTAssertEqual(StashMediaTime.label(3661.9), "61:01")
    }
}
