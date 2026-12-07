import XCTest

final class PocketUITests: XCTestCase {
    private func launch(_ screen: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", screen, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        if ["chat", "approval", "markdown", "child"].contains(screen) {
            XCTAssertTrue(app.textViews["conversation-composer"].waitForExistence(timeout: 10))
        } else if screen == "assistant" { XCTAssertTrue(app.textViews["assistant-composer"].waitForExistence(timeout: 10)) }
        else { XCTAssertTrue(app.buttons["home-tab-chats"].waitForExistence(timeout: 10)) }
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
        app.buttons["手动配对"].tap()
        XCTAssertTrue(app.textViews["pairing-code"].waitForExistence(timeout: 5))
        capture("02-pairing", app: app)
    }
    func testSecureFieldPaddingKeepsNativeSecureInput() {
        let app = launch("first-run")
        app.buttons["pair-computer"].tap()
        let ssh = app.staticTexts["Linux SSH 主机"]
        XCTAssertTrue(ssh.waitForExistence(timeout: 5)); ssh.tap()
        let password = app.secureTextFields["密码"]
        XCTAssertTrue(password.waitForExistence(timeout: 5))
        for _ in 0..<4 { if password.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(password.isHittable)
        password.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        password.typeText("test-only")
        XCTAssertFalse(app.textFields["密码"].exists)
        XCTAssertNotEqual(password.value as? String, "test-only")
        XCTAssertNotEqual(password.value as? String, "密码")
    }
    func testConversationCodeAndInlineControls() {
        let app = launch("chat")
        XCTAssertTrue(app.textViews["conversation-composer"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["home-tab-chats"].isHittable)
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
        XCTAssertTrue(app.staticTexts["工作对话"].waitForExistence(timeout: 5))
        capture("09-assistant-overview", app: app)
    }
    func testSettingsScreenshot() {
        let app = launch("settings")
        capture("10-settings", app: app)
    }
    func testRichMarkdownRemainsReadable() {
        let app = launch("markdown")
        XCTAssertTrue(app.textViews["conversation-composer"].waitForExistence(timeout: 5))
        capture("11-markdown-code", app: app)
        app.swipeDown(); app.swipeDown()
        XCTAssertTrue(app.staticTexts["这次改动"].exists)
        XCTAssertTrue(app.staticTexts["点击方框"].exists)
        capture("12-markdown-table", app: app)
    }
    func testChildReaderPreservesParentDraft() {
        let app = launch("child")
        let composer = app.textViews["conversation-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap(); composer.typeText("Keep my draft")
        app.buttons["conversation-menu"].tap(); app.buttons["子任务"].tap()
        app.staticTexts["Ada"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "子任务保留了原始结果")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(composer.isHittable)
        XCTAssertFalse(app.buttons["home-tab-chats"].isHittable)
        capture("15-child-reader", app: app)
        app.buttons["pocket-back"].firstMatch.tap()
        app.buttons["pocket-back"].firstMatch.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, "Keep my draft")
        XCTAssertFalse(app.buttons["home-tab-chats"].isHittable)
        app.buttons["pocket-back"].firstMatch.tap()
        XCTAssertTrue(app.buttons["home-tab-chats"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["home-tab-chats"].isHittable)
    }
    func testTutorialScenesAndCompletion() {
        continueAfterFailure = false
        let app = launch("settings")
        let appSettings = app.otherElements["settings-segments"].buttons["pocket-segment-2"]
        XCTAssertTrue(appSettings.waitForExistence(timeout: 5)); appSettings.tap()
        let settingsPage = app.scrollViews["settings-page:App"]
        XCTAssertTrue(settingsPage.waitForExistence(timeout: 5))
        let entry = app.buttons["settings-tutorial"]
        for _ in 0..<6 { if entry.isHittable { break }; settingsPage.swipeUp() }
        XCTAssertTrue(entry.isHittable); entry.tap()
        XCTAssertTrue(app.staticTexts["把 Codex 装进口袋"].waitForExistence(timeout: 5))
        capture("13-tutorial-pairing", app: app)
        for page in 1...10 {
            let progress = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "第 \(page) 页，共 10 页")).firstMatch
            XCTAssertTrue(progress.waitForExistence(timeout: 5))
            if page < 10 { app.buttons["tutorial-next"].tap() }
        }
        XCTAssertTrue(app.buttons["开始使用"].waitForExistence(timeout: 5))
        capture("14-tutorial-capture", app: app)
        app.buttons["开始使用"].tap()
        XCTAssertTrue(app.scrollViews["tutorial-pager"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(settingsPage.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["home-tab-chats"].waitForExistence(timeout: 5))
    }
}
