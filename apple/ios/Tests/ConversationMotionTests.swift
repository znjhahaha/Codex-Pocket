import XCTest
@testable import CodexPocket

final class ConversationMotionTests: XCTestCase {
    func testFollowRespondsToGrowingContentAndKeyboardButNeverItsOwnScrollOffset() {
        let before = ConversationViewport(height: 1200, offset: 600, viewport: 700, bottomInset: 100)
        var moved = before; moved.offset = 500
        XCTAssertFalse(moved.needsFollow(after: before))
        var streamed = before; streamed.height += 200
        XCTAssertTrue(streamed.needsFollow(after: before))
        var keyboard = before; keyboard.bottomInset += 250
        XCTAssertTrue(keyboard.needsFollow(after: before))
        var landed = streamed; landed.offset = landed.bottom
        XCTAssertFalse(landed.needsFollow(after: before))
    }
    func testOneArmingOnlyCarriesTheFirstNewEligibleUserRow() {
        var state = ConversationArrivalLedger()
        let source = CGRect(x: 50, y: 600, width: 240, height: 48)
        state.arrivalsAt = 0.32
        state.arm(source: source, present: ["old"], now: 1, motion: true)
        XCTAssertNil(state.take("old", user: true, tail: true, now: 2, motion: true).origin)
        XCTAssertNil(state.take("reply", user: false, tail: true, now: 2, motion: true).origin)
        XCTAssertEqual(state.take("new", user: true, tail: true, now: 2, motion: true).origin, source)
        XCTAssertNil(state.take("second", user: true, tail: true, now: 2, motion: true).origin)
    }
    func testFlightExpiresAndMotionOffNeverArms() {
        var state = ConversationArrivalLedger()
        state.arm(source: .zero, present: [], now: 0, motion: true)
        XCTAssertNil(state.take("late", user: true, tail: true, now: 8, motion: true).origin)
        state.arm(source: .zero, present: [], now: 9, motion: false)
        XCTAssertNil(state.take("off", user: true, tail: true, now: 10, motion: true).origin)
    }
    func testInitialAndReinsertedRowsDoNotArriveAndOlderHistoryIsIneligible() {
        var state = ConversationArrivalLedger(); state.arrivalsAt = 0.32
        state.seed(["initial"])
        XCTAssertFalse(state.take("initial", user: false, tail: true, now: 1, motion: true).fresh)
        XCTAssertFalse(state.take("early", user: false, tail: true, now: 0.2, motion: true).fresh)
        XCTAssertFalse(state.take("older", user: false, tail: false, now: 1, motion: true).fresh)
        XCTAssertTrue(state.take("new", user: false, tail: true, now: 1, motion: true).fresh)
        XCTAssertFalse(state.take("new", user: false, tail: true, now: 2, motion: true).fresh)
    }
    func testSettlingNeedsTwoStillFramesAndStopsAfterNineHundredMilliseconds() {
        let frame = ConversationViewport(height: 1000, offset: 500, viewport: 500, bottomInset: 0)
        var gate = ConversationSettleGate()
        XCTAssertFalse(gate.frame(frame, now: 0, resting: true))
        XCTAssertFalse(gate.frame(frame, now: 0.016, resting: true))
        XCTAssertTrue(gate.frame(frame, now: 0.032, resting: true))
        gate = ConversationSettleGate()
        XCTAssertFalse(gate.frame(frame, now: 0, resting: false))
        XCTAssertFalse(gate.frame(frame, now: 0.899, resting: false))
        XCTAssertTrue(gate.frame(frame, now: 0.9, resting: false))
    }
    func testFlightStartsAtTypedTextAndTracksAChangingTargetWithoutChangingLayout() {
        let origin = CGRect(x: 40, y: 600, width: 250, height: 44)
        let target = CGRect(x: 100, y: 320, width: 220, height: 60)
        let start = ConversationFlightPose(origin: origin, target: target, across: 0, rise: 0)
        XCTAssertEqual(target.minX + start.x + 16, origin.minX)
        XCTAssertEqual(target.minY + start.y + 11, origin.minY)
        XCTAssertEqual(start.alpha, 0); XCTAssertEqual(start.scale, 1.03, accuracy: 0.0001)
        let later = ConversationFlightPose(origin: origin, target: target.offsetBy(dx: 0, dy: -80), across: 0.5, rise: 0.5)
        XCTAssertEqual(later.y, 174.5)
        let end = ConversationFlightPose(origin: origin, target: target, across: 1, rise: 1)
        XCTAssertEqual(end.x, 0); XCTAssertEqual(end.y, 0); XCTAssertEqual(end.alpha, 1); XCTAssertEqual(end.scale, 1)
    }
}
