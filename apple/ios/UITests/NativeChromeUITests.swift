import XCTest

/// Exercise native tab selection on both the Liquid Glass and iOS 18 runtimes.
final class NativeChromeUITests: XCTestCase {
    func testNativeTabsKeepTheirDestinations() {
        let app = launch("light")
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 10))
        XCTAssertTrue(tabs.buttons["对话"].isSelected)
        capture("glass-01-sessions", app)
        tabs.buttons["灵感"].tap()
        XCTAssertTrue(app.textFields["stash-quick-input"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs.buttons["灵感"].isSelected)
        capture("glass-02-stash", app)
        tabs.buttons["助理"].tap()
        XCTAssertTrue(app.textViews["assistant-composer"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs.buttons["助理"].isSelected)
        capture("glass-03-assistant", app)
        tabs.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs.buttons["设置"].isSelected)
        capture("glass-04-settings", app)
        tabs.buttons["对话"].tap()
        XCTAssertTrue(app.staticTexts["让灵感收件箱更顺手"].firstMatch.waitForExistence(timeout: 5))
    }

    func testDarkFloatingComposerWithKeyboard() {
        let app = launch("dark")
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 10))
        tabs.buttons["灵感"].tap()
        let field = app.textFields["stash-quick-input"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText("Glass keeps this idea")
        XCTAssertTrue(app.buttons["stash-save"].isHittable)
        capture("glass-05-dark-keyboard", app)
        app.buttons["stash-save"].tap()
        XCTAssertTrue(app.staticTexts["Glass keeps this idea"].firstMatch.waitForExistence(timeout: 5))
    }

    private func launch(_ appearance: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "home", "-appearance", appearance, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        return app
    }
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
