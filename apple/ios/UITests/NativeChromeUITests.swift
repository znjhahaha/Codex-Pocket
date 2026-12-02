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

    func testLargeTextAndCustomReducedEffectsKeepControlsReachable() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "settings", "--large-text-reduced-effects", "-appearance", "light", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 10))
        capture("glass-06-accessible-settings", app)
        let tutorial = app.staticTexts["使用教程"]
        for _ in 0..<10 { if tutorial.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(tutorial.isHittable); tutorial.tap()
        XCTAssertTrue(app.staticTexts["把电脑带在身边"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["继续"].isHittable)
        capture("glass-07-accessible-tutorial", app)
        app.buttons["关闭"].tap()
        app.tabBars.buttons["灵感"].tap()
        XCTAssertTrue(app.textFields["stash-quick-input"].waitForExistence(timeout: 5))
        capture("glass-08-accessible-floating-bar", app)
    }

    func testNativeModelPickerAndNoteReferenceList() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "chat", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let composer = app.textViews["conversation-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        app.buttons["conversation-menu"].tap(); app.buttons["模型与思考"].tap()
        let picker = app.buttons["conversation-model-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5)); picker.tap()
        let option = app.buttons["测试模型"]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        XCTAssertTrue(option.isSelected)
        capture("glass-09-model-picker", app)
        option.tap()
        let modelPage = app.navigationBars["模型"]
        if modelPage.exists { modelPage.buttons["BackButton"].tap() }
        let done = app.navigationBars["模型与思考"].buttons["完成"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        app.buttons["添加与设置"].tap(); app.buttons["引用灵感"].tap()
        let note = app.staticTexts["周末去看展"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        capture("glass-10-note-picker", app)
        note.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, "[Stash #2]")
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
