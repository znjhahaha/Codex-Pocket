import XCTest
@testable import PocketCore

/// Port of Android `ui/StreamPaceTest.kt`: what has arrived is let out evenly, nothing is held back for long.
final class StreamPaceTests: XCTestCase {
    private let frame = 1.0 / 60

    func testABurstIsLetOutOverAFewFramesAndIsAllThereWithinThreeQuartersOfASecond() {
        var pace = StreamPace(shown: 100)
        let shown = (1...45).map { _ in pace.advance(target: 400, seconds: frame) }
        XCTAssertGreaterThan(shown[0], 100)
        XCTAssertTrue(zip(shown, shown.dropFirst()).allSatisfy { $1 >= $0 })
        let biggest = zip(shown, shown.dropFirst()).map { $1 - $0 }.max() ?? 0
        XCTAssertLessThan(biggest, 60, "one frame took \(biggest) characters")
        XCTAssertLessThan(shown[5], 400)
        XCTAssertEqual(shown.last, 400)
    }

    func testASteadyStreamIsShownAboutAsFastAsItArrivesAndNeverFallsFarBehind() {
        var pace = StreamPace(shown: 0)
        var arrived = 0
        var shown = 0
        var behind: [Int] = []
        for tick in 0..<600 {
            if tick % 3 == 0 { arrived += 6 } // 120 characters a second, in small pieces
            shown = pace.advance(target: arrived, seconds: frame)
            if tick > 60 { behind.append(arrived - shown) }
        }
        XCTAssertLessThanOrEqual(behind.max() ?? 0, 60, "fell \(behind.max() ?? 0) characters behind")
        XCTAssertGreaterThan(shown, arrived - 60)
    }

    func testTheLastOfAReplyThatHasEndedComesOutSoonerAndASlowTailStillMoves() {
        var writing = StreamPace(shown: 0), ended = StreamPace(shown: 0)
        for _ in 0..<6 { writing.advance(target: 200, seconds: frame); ended.advance(target: 200, seconds: frame, finishing: true) }
        XCTAssertGreaterThan(ended.position, writing.position)
        var tail = StreamPace(shown: 0)
        let steps = (1...20).map { _ in tail.advance(target: 3, seconds: frame) }
        XCTAssertEqual(steps.last, 3)
        XCTAssertEqual(tail.advance(target: 3, seconds: frame), 3)
    }

    func testALateFrameDoesNotEmptyTheBacklogAtOnceAndShorterTextIsFollowedDown() {
        var pace = StreamPace(shown: 0)
        XCTAssertLessThan(pace.advance(target: 2_000, seconds: 2.0), 800)
        XCTAssertEqual(pace.advance(target: 10, seconds: frame), 10)
        pace.reset(length: 4)
        XCTAssertEqual(pace.position, 4)
    }

    func testTheShownPartNeverEndsInsideOneCharacter() {
        let text = "a😀b"
        XCTAssertEqual(StreamText.cut(text, 2), "a😀")
        XCTAssertEqual(StreamText.cut(text, 3), text)
        XCTAssertEqual(StreamText.cut(text, 99), text)
        XCTAssertEqual(StreamText.cut(text, -1), "")
        XCTAssertEqual(StreamText.cut("", 3), "")
    }

    func testFollowingTheEndGlidesOverALineAndGoesStraightToAnythingFar() {
        XCTAssertNil(transcriptFollowStep(distance: 48, viewport: 2000, motion: false))
        XCTAssertNil(transcriptFollowStep(distance: 900, viewport: 2000, motion: true))
        XCTAssertNil(transcriptFollowStep(distance: 0, viewport: 2000, motion: true))
        var left = 48.0
        var frames = 0
        while left > 0, let step = transcriptFollowStep(distance: left.rounded(.up), viewport: 2000, motion: true) {
            left -= step; frames += 1
        }
        XCTAssertTrue((4...10).contains(frames), "took \(frames) frames")
        XCTAssertEqual(transcriptFollowStep(distance: 2, viewport: 2000, motion: true), 2)
    }
}
