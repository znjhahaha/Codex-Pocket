import XCTest
import PocketCore
@testable import CodexPocket

final class AssistantPresentationTests: XCTestCase {
    func testGreetingMatchesAndroidDayPeriods() {
        for (hour, label) in [(0, "夜深了"), (4, "夜深了"), (5, "早上好"), (10, "早上好"), (11, "中午好"), (12, "中午好"), (13, "下午好"), (17, "下午好"), (18, "晚上好"), (22, "晚上好"), (23, "夜深了")] {
            XCTAssertEqual(AssistantPresentation.greeting(hour: hour), label)
        }
    }
    func testNoteCompletionReplacesOnlyTrailingQuery() throws {
        let text = "处理 [Stash #1]，再看 #项目", range = try XCTUnwrap(AssistantPresentation.noteQuery("处理 [Stash #1]，再看 #项目"))
        XCTAssertEqual(String(text[range]), "#项目")
        XCTAssertEqual(String(text[..<range.lowerBound]) + "[Stash #2] ", "处理 [Stash #1]，再看 [Stash #2] ")
        XCTAssertNil(AssistantPresentation.noteQuery("[Stash #2]")); XCTAssertNil(AssistantPresentation.noteQuery("#项目 "))
    }
    func testTypingDotsHaveAndroidPeakRestAndStagger() {
        XCTAssertEqual(AssistantDotPhase.value(elapsed: 0, index: 0), 0)
        XCTAssertEqual(AssistantDotPhase.value(elapsed: 0.28, index: 0), 1, accuracy: 0.0001)
        XCTAssertEqual(AssistantDotPhase.value(elapsed: 0.62, index: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(AssistantDotPhase.value(elapsed: 0.8, index: 0), 0)
        XCTAssertEqual(AssistantDotPhase.value(elapsed: 0.42, index: 1), 1, accuracy: 0.0001)
    }
    func testUnchangedScheduleFieldsRetainExactExpiredInstant() throws {
        var original = AssistantScheduleDraft(now: Date(timeIntervalSince1970: 1_700_000_000), zone: "UTC")
        original.date = Date(timeIntervalSince1970: 1_600_000_000.123)
        var draft = original; draft.prompt = "Change only words"; draft.missedPolicy = "run_once"
        let saved = try AssistantScheduleFields.applying(to: draft, original: original, date: AssistantScheduleFields.date(original), time: AssistantScheduleFields.time(original), interval: "60")
        XCTAssertEqual(saved.date, original.date); XCTAssertEqual(saved.prompt, draft.prompt); XCTAssertEqual(saved.missedPolicy, "run_once")
    }
    func testChangedScheduleUsesChosenZoneAndRejectsInvalidDate() throws {
        let draft = AssistantScheduleDraft(zone: "Asia/Shanghai")
        let saved = try AssistantScheduleFields.applying(to: draft, original: draft, date: "2026-12-06", time: "09:30", interval: "60")
        XCTAssertEqual(ISO8601DateFormatter().string(from: saved.date), "2026-12-06T01:30:00Z")
        XCTAssertThrowsError(try AssistantScheduleFields.applying(to: draft, original: draft, date: "2026-02-30", time: "09:30", interval: "60"))
    }
    func testIntervalChangePreservesWritesAndRejectsZero() throws {
        var draft = AssistantScheduleDraft(zone: "UTC"); draft.kind = "Interval"; draft.writes = true
        let saved = try AssistantScheduleFields.applying(to: draft, original: draft, date: "", time: "", interval: "15")
        XCTAssertEqual(saved.interval, 15); XCTAssertTrue(saved.writes)
        XCTAssertThrowsError(try AssistantScheduleFields.applying(to: draft, original: draft, date: "", time: "", interval: "0"))
    }
}
