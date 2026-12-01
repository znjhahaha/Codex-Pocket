import XCTest

final class PocketUITests: XCTestCase {
    private func launch(_ screen: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", screen, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
        return app
    }
    private func capture(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testFirstRunAndPairingScreen() {
        let app = launch("first-run")
        XCTAssertTrue(app.buttons["pair-computer"].waitForExistence(timeout: 5))
        capture("01-first-run", app: app)
        app.buttons["pair-computer"].tap()
        XCTAssertTrue(app.textViews["pairing-code"].waitForExistence(timeout: 5))
        capture("02-pairing", app: app)
    }
    func testConversationCodeAndInlineControls() {
        let app = launch("chat")
        XCTAssertTrue(app.textViews["conversation-composer"].waitForExistence(timeout: 5))
        capture("03-conversation", app: app)
        app.swipeUp()
        capture("04-conversation-code", app: app)
    }
    func testApprovalReviewScreenshot() {
        let app = launch("approval")
        app.swipeUp(); app.swipeUp()
        XCTAssertTrue(app.staticTexts["需要你的允许"].waitForExistence(timeout: 5))
        capture("05-approval", app: app)
    }
    func testStashCapturePersistsAndOpens() {
        let app = launch("stash")
        let input = app.textFields["stash-quick-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        capture("06-stash", app: app)
        input.tap(); input.typeText("A saved idea")
        app.buttons["stash-save"].tap()
        XCTAssertTrue(app.staticTexts["A saved idea"].firstMatch.waitForExistence(timeout: 5))
        app.staticTexts["A saved idea"].firstMatch.tap()
        capture("07-stash-editor", app: app)
    }
    func testAssistantAndOverviewScreenshots() {
        let app = launch("assistant")
        XCTAssertTrue(app.textViews["assistant-composer"].waitForExistence(timeout: 5))
        capture("08-assistant", app: app)
        app.buttons["assistant-title-menu"].tap()
        XCTAssertTrue(app.staticTexts["工作与计划"].waitForExistence(timeout: 5))
        capture("09-assistant-overview", app: app)
    }
    func testSettingsScreenshot() {
        let app = launch("settings")
        capture("10-settings", app: app)
    }
}
