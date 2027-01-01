import XCTest
@testable import PocketCore

/// Port of Android `PocketRepository`'s live thread status: each conversation's row follows its own events.
final class ThreadStatusTests: XCTestCase {
    func testStartedAndCompletedTurnsSayRunningAndTheirResult() {
        XCTAssertEqual(ThreadStatus.after(method: "turn/started", params: ["threadId": "t"], current: "idle"), "active")
        XCTAssertEqual(ThreadStatus.after(method: "turn/completed", params: ["threadId": "t", "turn": ["status": "failed"]], current: "active"), "failed")
        XCTAssertEqual(ThreadStatus.after(method: "turn/completed", params: ["threadId": "t", "turn": ["id": "x"]], current: "active"), "completed")
    }

    func testAThreadStatusChangeCarriesItsTypeAndOtherEventsSayNothing() {
        XCTAssertEqual(ThreadStatus.after(method: "thread/status/changed", params: ["threadId": "t", "status": ["type": "idle"]], current: "active"), "idle")
        XCTAssertEqual(ThreadStatus.after(method: "thread/status/changed", params: ["threadId": "t"], current: "active"), "active")
        XCTAssertNil(ThreadStatus.after(method: "thread/status/changed", params: ["threadId": "t"], current: ""))
        XCTAssertNil(ThreadStatus.after(method: "item/completed", params: ["threadId": "t"], current: "active"))
    }

    func testTheThreadAnEventSpeaksOfIsItsThreadIdOrTheThreadItCarries() {
        XCTAssertEqual(ThreadStatus.thread(["threadId": "a", "thread": ["id": "b"]]), "a")
        XCTAssertEqual(ThreadStatus.thread(["thread": ["id": "b"]]), "b")
        XCTAssertEqual(ThreadStatus.thread([:]), "")
    }
}
