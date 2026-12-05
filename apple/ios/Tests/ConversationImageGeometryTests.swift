import XCTest
@testable import CodexPocket

final class ConversationImageGeometryTests: XCTestCase {
    func testAndroidGeometryForTwoFourAndNineImages() {
        let two = ConversationImageGeometry(count: 2, availableWidth: 260)
        XCTAssertEqual(two.width, 212); XCTAssertEqual(two.height, 174); XCTAssertEqual(two.cell, 104)
        let four = ConversationImageGeometry(count: 4, availableWidth: 260)
        XCTAssertEqual(four.width, 212); XCTAssertEqual(four.height, 212)
        let nine = ConversationImageGeometry(count: 12, availableWidth: 260)
        XCTAssertEqual(nine.width, 260); XCTAssertEqual(nine.height, 260); XCTAssertEqual(nine.shown, 9)
    }
    func testDeckAndGridShareFrameAndExactGridEndpoints() {
        let geometry = ConversationImageGeometry(count: 5, availableWidth: 250)
        for index in 0..<5 {
            let end = geometry.pose(index: index, alignEnd: false, progress: 1)
            XCTAssertEqual(end.size, geometry.cell)
            XCTAssertEqual(end.rotation, 0)
            XCTAssertEqual(end.gridFraction, 1)
            XCTAssertEqual(end.x, CGFloat(index % 3) * (geometry.cell + 4), accuracy: 0.001)
        }
        let deck = geometry.pose(index: 2, alignEnd: false, progress: 0)
        XCTAssertEqual(deck.rotation, 7)
        XCTAssertEqual(deck.size, geometry.card)
    }
    func testEveryFrameStaysInsideReservedGeometryOnNarrowScreens() {
        for count in 2...12 {
            for width in [CGFloat(90), 150, 250, 400] {
                let geometry = ConversationImageGeometry(count: count, availableWidth: width)
                for index in 0..<geometry.shown {
                    for frame in 0...40 {
                        let pose = geometry.pose(index: index, alignEnd: true, progress: Double(frame) / 40)
                        XCTAssertGreaterThanOrEqual(pose.x, -0.01)
                        XCTAssertGreaterThanOrEqual(pose.y, -0.01)
                        XCTAssertLessThanOrEqual(pose.x + pose.size, geometry.width + 0.01)
                        XCTAssertLessThanOrEqual(pose.y + pose.size, geometry.height + 0.01)
                    }
                }
            }
        }
    }
}
