import XCTest
@testable import PocketCore

final class ReadingPositionTests: XCTestCase {
    func testComposerAndKeyboardInsetsDoNotTurnReadingIntoFollowing() {
        XCTAssertFalse(ReadingPosition.isNearLatest(contentHeight: 2000, offset: 1370, viewportHeight: 600, bottomInset: 120))
        XCTAssertFalse(ReadingPosition.isNearLatest(contentHeight: 2000, offset: 1670, viewportHeight: 600, bottomInset: 420))
        XCTAssertTrue(ReadingPosition.isNearLatest(contentHeight: 2000, offset: 1520, viewportHeight: 600, bottomInset: 120))
        XCTAssertTrue(ReadingPosition.isNearLatest(contentHeight: 200, offset: -100, viewportHeight: 600, bottomInset: 120))
    }
    func testSavedRowSurvivesEarlierPagesAndNewStreamingRows() {
        let saved = ReadingPosition(rowID: "middle", followsLatest: false)
        XCTAssertEqual(saved.restored(in: ["older", "middle", "latest", "new"]), saved)
        XCTAssertEqual(ReadingPosition(rowID: "old-tail").restored(in: ["new-tail"]), ReadingPosition())
    }
    func testRollbackKeepsReadingModeAndScopesDoNotShareAnAnchor() async throws {
        XCTAssertEqual(ReadingPosition(rowID: "removed", followsLatest: false).restored(in: ["retained"]), ReadingPosition(rowID: "retained", followsLatest: false))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root); removeAfterClosing(store, root: root)
        let first = ThreadKey(computer: "one", store: "profile", thread: "same")
        let second = ThreadKey(computer: "two", store: "profile", thread: "same")
        let saved = ReadingPosition(rowID: "middle", followsLatest: false)
        try await store.put(saved, bucket: "reading", key: first.encoded)
        let other = try await store.get(ReadingPosition.self, bucket: "reading", key: second.encoded)
        XCTAssertNil(other)
        let original = try await store.get(ReadingPosition.self, bucket: "reading", key: first.encoded)
        XCTAssertEqual(original, saved)
    }
}
