import XCTest

final class ReadingPositionUITests: XCTestCase {
    func testReadingCachedHistorySurvivesFinishingTheNetworkRead() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "reading-loading", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let tail = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "阅读位置 59")).firstMatch
        expectVisible(tail)
        let scroll = app.scrollViews["conversation-history"]
        scroll.swipeDown(); scroll.swipeDown()
        XCTAssertFalse(tail.isHittable)
        app.buttons["conversation-menu"].tap()
        app.buttons["完成历史读取（测试）"].tap()
        XCTAssertTrue(app.buttons["回到最新消息"].waitForExistence(timeout: 5))
        XCTAssertFalse(tail.isHittable)
        let newTail = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "阅读位置 60")).firstMatch
        XCTAssertFalse(newTail.isHittable)
        app.buttons["回到最新消息"].tap()
        expectVisible(newTail)
    }
    func testSavedReadingPositionAndLatestModeSurviveReopening() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "reading", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let middle = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "阅读位置 20")).firstMatch
        expectVisible(middle)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let chat = app.staticTexts["让灵感收件箱更顺手"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5)); chat.tap()
        expectVisible(middle)
        let latest = app.buttons["回到最新消息"]
        XCTAssertTrue(latest.waitForExistence(timeout: 5)); latest.tap()
        let tail = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "阅读位置 59")).firstMatch
        expectVisible(tail)
        app.navigationBars.buttons.element(boundBy: 0).tap(); chat.tap()
        expectVisible(tail)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "conversation-reading-position"; screenshot.lifetime = .keepAlways; add(screenshot)
    }
    private func expectVisible(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 8), .completed, file: file, line: line)
    }
}
