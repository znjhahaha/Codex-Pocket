import XCTest

final class ReadingPositionUITests: XCTestCase {
    func testReadingCachedHistorySurvivesFinishingTheNetworkRead() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "reading-loading", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        openFromDirectory(app)
        let tail = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "阅读位置 59")).firstMatch
        expectVisible(tail)
        let scroll = app.scrollViews["conversation-history"]
        scroll.swipeDown(); scroll.swipeDown()
        XCTAssertFalse(tail.isHittable)
        let middle = try visibleMarker(in: scroll)
        app.buttons["conversation-menu"].tap()
        app.buttons["完成历史读取（测试）"].tap()
        expectVisible(app.staticTexts[middle].firstMatch)
        XCTAssertTrue(app.buttons["回到最新消息"].waitForExistence(timeout: 5))
        XCTAssertFalse(tail.isHittable)
        let newTail = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "阅读位置 60")).firstMatch
        XCTAssertFalse(newTail.isHittable)
        app.buttons["conversation-menu"].tap()
        app.buttons["追加流式内容（测试）"].tap()
        expectVisible(app.staticTexts[middle].firstMatch)
        XCTAssertFalse(newTail.isHittable)
        app.buttons["回到最新消息"].tap()
        expectVisible(newTail)
        expectVisible(app.staticTexts["流式开始"])
        app.buttons["conversation-menu"].tap()
        app.buttons["追加流式内容（测试）"].tap()
        expectVisible(app.staticTexts["流式末尾"])
        XCTAssertFalse(app.buttons["回到最新消息"].exists)
    }
    func testSavedReadingPositionAndLatestModeSurviveReopening() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "reading", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["POCKET_READING_TEST_STORE"] = UUID().uuidString
        openFromDirectory(app)
        let middle = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "阅读位置 20")).firstMatch
        expectVisible(middle)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let chat = app.staticTexts["让灵感收件箱更顺手"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5)); chat.tap()
        expectVisible(middle)
        let scroll = app.scrollViews["conversation-history"]
        scroll.swipeUp(); scroll.swipeUp()
        XCTAssertFalse(middle.isHittable)
        let chosen = try visibleMarker(in: scroll)
        app.terminate()
        openFromDirectory(app)
        expectVisible(app.staticTexts[chosen].firstMatch)
        let latest = app.buttons["回到最新消息"]
        XCTAssertTrue(latest.waitForExistence(timeout: 5)); latest.tap()
        let tail = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "阅读位置 59")).firstMatch
        expectVisible(tail)
        app.navigationBars.buttons.element(boundBy: 0).tap(); chat.tap()
        expectVisible(tail)
        app.terminate()
        openFromDirectory(app)
        expectVisible(tail)
        XCTAssertFalse(latest.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "conversation-reading-position"; screenshot.lifetime = .keepAlways; add(screenshot)
    }
    private func openFromDirectory(_ app: XCUIApplication) {
        app.launch()
        let chat = app.staticTexts["让灵感收件箱更顺手"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 15)); chat.tap()
        XCTAssertTrue(app.scrollViews["conversation-history"].waitForExistence(timeout: 10))
    }
    private func visibleMarker(in scroll: XCUIElement) throws -> String {
        let viewport = scroll.frame
        let markers = scroll.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "阅读位置 "))
        let marker = try XCTUnwrap(markers.allElementsBoundByIndex.first {
            abs($0.frame.midY - viewport.midY) < viewport.height / 5 && $0.isHittable
        })
        return marker.label
    }
    private func expectVisible(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 8), .completed, file: file, line: line)
    }
}
