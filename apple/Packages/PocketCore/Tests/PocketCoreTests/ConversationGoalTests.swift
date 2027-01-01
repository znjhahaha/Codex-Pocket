import XCTest
@testable import PocketCore

/// Port of Android `ConversationGoalStripUiTest` and `PocketRepository.setGoal`.
final class ConversationGoalTests: XCTestCase {
    func testNothingIsShownWithoutAGoal() {
        XCTAssertNil(ConversationGoal.shown(nil))
        XCTAssertNil(ConversationGoal.shown(.null))
        XCTAssertNil(ConversationGoal.shown(["objective": "  ", "status": "active"]))
    }

    func testTheObjectiveIsTrimmedAndAPausedGoalSaysSo() {
        let active: JSON = ["objective": "  把登录页修好 ", "status": "active"]
        XCTAssertNotNil(ConversationGoal.shown(active))
        XCTAssertEqual(ConversationGoal.shown(active)?["objective"].string, "  把登录页修好 ")
        XCTAssertEqual(ConversationGoal.objective(active), "把登录页修好")
        XCTAssertFalse(ConversationGoal.paused(active))
        XCTAssertTrue(ConversationGoal.paused(["objective": "把登录页修好", "status": "paused"]))
    }

    func testSettingPausingAndClearingSendTheGoalRequests() {
        let set = ConversationGoal.request(objective: "  把登录页修好  ")
        XCTAssertEqual(set.method, "thread/goal/set")
        XCTAssertEqual(set.params["origin"].string, "user")
        XCTAssertEqual(set.params["objective"].string, "把登录页修好")
        XCTAssertEqual(set.params["status"].string, "active")
        let pause = ConversationGoal.request(objective: "把登录页修好", paused: true)
        XCTAssertEqual(pause.method, "thread/goal/set")
        XCTAssertEqual(pause.params["status"].string, "paused")
        XCTAssertEqual(pause.params["objective"].string, "把登录页修好")
        let clear = ConversationGoal.request(objective: nil)
        XCTAssertEqual(clear.method, "thread/goal/clear")
        XCTAssertEqual(clear.params["origin"].string, "user")
        XCTAssertTrue(clear.params["objective"].isNull)
        XCTAssertTrue(clear.params["status"].isNull)
    }
}
