import XCTest
@testable import CodexPocket

final class ConversationComposerFocusTests: XCTestCase {
    func testPreviewFocusSurvivesWaitingForTheKeyboard() {
        var focus = ConversationComposerFocus()
        XCTAssertTrue(focus.compact(readingHistory: true, menuOpen: false))
        focus.restore()
        focus.reconcile(readingHistory: true, transcriptScrolling: false, menuOpen: false)
        XCTAssertFalse(focus.compact(readingHistory: true, menuOpen: false))
        focus.didFocus(true)
        focus.reconcile(readingHistory: true, transcriptScrolling: false, menuOpen: false)
        XCTAssertTrue(focus.focused)
        XCTAssertEqual(focus.resignRequest, 0)
    }

    func testHistoryDragReleasesFocusWithSoftwareOrHardwareKeyboard() {
        for softwareKeyboard in [false, true] {
            var focus = ConversationComposerFocus()
            focus.didFocus(true); focus.keyboardVisible = softwareKeyboard
            focus.reconcile(readingHistory: true, transcriptScrolling: false, menuOpen: false)
            focus.reconcile(readingHistory: true, transcriptScrolling: true, menuOpen: false)
            XCTAssertFalse(focus.focused)
            XCTAssertEqual(focus.resignRequest, 1)
            focus.keyboardVisible = false
            focus.reconcile(readingHistory: true, transcriptScrolling: true, menuOpen: false)
            XCTAssertTrue(focus.compact(readingHistory: true, menuOpen: false))
            XCTAssertEqual(focus.resignRequest, 1, "The same drag only resigns once")
        }
    }

    func testHistoryThresholdAfterScrollStopsStillEndsThatFocusSession() {
        var focus = ConversationComposerFocus()
        focus.didFocus(true)
        focus.reconcile(readingHistory: false, transcriptScrolling: true, menuOpen: false)
        focus.reconcile(readingHistory: false, transcriptScrolling: false, menuOpen: false)
        XCTAssertTrue(focus.focused)
        focus.reconcile(readingHistory: true, transcriptScrolling: false, menuOpen: false)
        XCTAssertFalse(focus.focused)
        XCTAssertEqual(focus.resignRequest, 1)
    }

    func testReopeningPreviewDoesNotInheritThePreviousHistoryGesture() {
        var focus = ConversationComposerFocus()
        focus.didFocus(true)
        focus.reconcile(readingHistory: true, transcriptScrolling: true, menuOpen: false)
        focus.restore()
        focus.reconcile(readingHistory: true, transcriptScrolling: true, menuOpen: false)
        XCTAssertTrue(focus.restoringFocus)
        focus.reconcile(readingHistory: true, transcriptScrolling: false, menuOpen: false)
        focus.didFocus(true)
        focus.reconcile(readingHistory: true, transcriptScrolling: false, menuOpen: false)
        XCTAssertTrue(focus.focused)
        XCTAssertEqual(focus.resignRequest, 1)
    }

    func testMenuInteractionDoesNotBecomeAHistoryGesture() {
        var focus = ConversationComposerFocus()
        focus.didFocus(true)
        focus.reconcile(readingHistory: true, transcriptScrolling: true, menuOpen: true)
        XCTAssertTrue(focus.focused)
        XCTAssertFalse(focus.compact(readingHistory: true, menuOpen: true))
        focus.reconcile(readingHistory: true, transcriptScrolling: false, menuOpen: false)
        XCTAssertTrue(focus.focused)
        XCTAssertEqual(focus.resignRequest, 0)
    }

    func testActualKeyboardDismissalReleasesFocusAfterTheMenuCloses() {
        var focus = ConversationComposerFocus()
        focus.didFocus(true); focus.keyboardVisible = true
        focus.reconcile(readingHistory: true, transcriptScrolling: false, menuOpen: false)
        focus.keyboardVisible = false
        focus.reconcile(readingHistory: true, transcriptScrolling: false, menuOpen: true)
        XCTAssertTrue(focus.focused)
        focus.reconcile(readingHistory: true, transcriptScrolling: false, menuOpen: false)
        XCTAssertFalse(focus.focused)
        XCTAssertTrue(focus.compact(readingHistory: true, menuOpen: false))
    }

    func testFocusLossClearsOldKeyboardAndGestureEvidence() {
        var focus = ConversationComposerFocus()
        focus.didFocus(true); focus.keyboardVisible = true
        focus.reconcile(readingHistory: false, transcriptScrolling: true, menuOpen: false)
        focus.didFocus(false); focus.keyboardVisible = false
        focus.didFocus(true)
        focus.reconcile(readingHistory: true, transcriptScrolling: false, menuOpen: false)
        XCTAssertTrue(focus.focused)
        XCTAssertEqual(focus.resignRequest, 0)
    }
}
