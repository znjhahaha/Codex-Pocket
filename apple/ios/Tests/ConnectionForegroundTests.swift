import XCTest
@testable import CodexPocket

final class ConnectionForegroundTests: XCTestCase {
    @MainActor func testReturningOfflineStartsANewGraceWindowBeforeReconnecting() async {
        let model = PocketModel()
        model.foreground = false
        model.connectingSince = Date(timeIntervalSinceNow: -60)
        XCTAssertNotNil(model.offlineLabel)
        let returned = Date()
        await model.setForeground(true)
        XCTAssertGreaterThanOrEqual(model.connectingSince ?? .distantPast, returned)
        XCTAssertNil(model.offlineLabel)
        XCTAssertFalse(model.online, "Presentation grace does not authenticate a connection")
    }

    @MainActor func testDuplicateForegroundAndRetryKeepTheOriginalDeadline() async {
        let model = PocketModel()
        let started = Date(timeIntervalSinceNow: -60)
        model.connectingSince = started
        await model.setForeground(true)
        model.startConnection()
        XCTAssertEqual(model.connectingSince, started)
        XCTAssertNotNil(model.offlineLabel)
    }

    @MainActor func testBackgroundDoesNotStartTheForegroundGraceClock() async {
        let model = PocketModel()
        let started = Date(timeIntervalSinceNow: -60)
        model.connectingSince = started
        await model.setForeground(false)
        XCTAssertEqual(model.connectingSince, started)
        XCTAssertFalse(model.foreground)
    }

    @MainActor func testReturningWhileStillOnlineDoesNotStartReconnectPresentation() async {
        let model = PocketModel()
        model.foreground = false
        model.online = true
        await model.setForeground(true)
        XCTAssertNil(model.connectingSince)
        XCTAssertNil(model.offlineLabel)
    }
}
