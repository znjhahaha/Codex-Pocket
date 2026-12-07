import XCTest

/// Keep Pocket navigation, accessibility and input behavior on both supported runtimes.
final class NativeChromeUITests: XCTestCase {
    func testHomePillCanBeCarriedToAnotherTab() {
        let app = launch("light")
        let chats = app.buttons["home-tab-chats"]
        let notes = app.buttons["home-tab-stash"]
        XCTAssertTrue(chats.waitForExistence(timeout: 10))
        let start = chats.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let finish = notes.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // Carry to the destination and stop before lifting. The default drag
        // releases at roughly 500 pt/s, which can intentionally throw the pill
        // into the next tab under the shared Android momentum rule.
        start.press(forDuration: 0.1, thenDragTo: finish, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(app.textFields["stash-quick-input"].waitForExistence(timeout: 5))
        XCTAssertTrue(notes.isSelected)
        capture("pocket-dragged-home-pill", app)
    }

    func testManagementKeepsAndroidThreePages() {
        let app = launch("light")
        XCTAssertTrue(app.buttons["home-tab-devices"].waitForExistence(timeout: 10))
        app.buttons["home-tab-devices"].tap()
        XCTAssertTrue(app.buttons["pocket-segment-0"].firstMatch.waitForExistence(timeout: 5))
        capture("pocket-management-connection", app)
        app.buttons["pocket-segment-1"].firstMatch.tap()
        XCTAssertTrue(app.scrollViews["usage-screen"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["未提供费用"].waitForExistence(timeout: 5))
        capture("pocket-management-usage", app)
        app.buttons["pocket-segment-2"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["外观"].firstMatch.waitForExistence(timeout: 5))
        capture("pocket-management-app", app)
        let version = app.buttons.containing(.staticText, identifier: "版本信息").firstMatch
        for _ in 0..<8 { if version.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(version.isHittable); version.tap()
        XCTAssertTrue(app.buttons["知道了"].waitForExistence(timeout: 5))
        capture("pocket-version-information", app)
        app.buttons["知道了"].tap()
    }
    func testConversationRetainsNativeSwipeBack() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "chat", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.textViews["conversation-composer"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textViews["conversation-composer"].isHittable)
        capture("pocket-back-before", app)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        let finish = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: finish)
        capture("pocket-back-after", app)
        let home = app.buttons["home-tab-chats"]
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        XCTAssertTrue(home.isHittable)
    }

    func testUsageKeepsReadStatisticsWhenTheConnectionDrops() {
        let app = launch("light")
        XCTAssertTrue(app.buttons["home-tab-devices"].waitForExistence(timeout: 10))
        app.buttons["home-tab-devices"].tap()
        app.buttons["pocket-segment-1"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["未提供费用"].waitForExistence(timeout: 5))
        app.buttons["pocket-segment-0"].firstMatch.tap()
        let reconnect = app.buttons.containing(.staticText, identifier: "重新连接").firstMatch
        for _ in 0..<5 { if reconnect.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(reconnect.isHittable); reconnect.tap()
        app.buttons["pocket-segment-1"].firstMatch.tap()
        let refresh = app.buttons["刷新用量"]
        let disconnected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: refresh)
        XCTAssertEqual(XCTWaiter.wait(for: [disconnected], timeout: 5), .completed)
        XCTAssertTrue(app.staticTexts["未提供费用"].exists)
        XCTAssertTrue(app.otherElements["usage-metrics"].exists)
        XCTAssertFalse(app.staticTexts["电脑暂时离线"].exists)
        capture("pocket-usage-retained-offline", app)
    }

    func testNativeTabsKeepTheirDestinations() {
        let app = launch("light")
        let tabs = app
        XCTAssertTrue(tabs.buttons["home-tab-chats"].waitForExistence(timeout: 10))
        XCTAssertTrue(tabs.buttons["home-tab-chats"].isSelected)
        XCTAssertFalse(app.tabBars.firstMatch.exists, "Pocket draws the home dock; the system bar must stay hidden")
        capture("pocket-01-sessions", app)
        tabs.buttons["home-tab-stash"].tap()
        XCTAssertTrue(app.textFields["stash-quick-input"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs.buttons["home-tab-stash"].isSelected)
        capture("pocket-02-stash", app)
        tabs.buttons["home-assistant"].tap()
        XCTAssertTrue(app.textViews["assistant-composer"].waitForExistence(timeout: 5))
        XCTAssertFalse(tabs.buttons["home-tab-chats"].isHittable)
        capture("pocket-03-assistant", app)
        app.buttons["pocket-back"].firstMatch.tap()
        tabs.buttons["home-tab-devices"].tap()
        XCTAssertTrue(app.staticTexts["管理"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(tabs.buttons["home-tab-devices"].isSelected)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        capture("pocket-04-settings", app)
        tabs.buttons["home-tab-chats"].tap()
        XCTAssertTrue(app.staticTexts["让灵感收件箱更顺手"].firstMatch.waitForExistence(timeout: 5))
    }

    func testDarkFloatingComposerWithKeyboard() {
        let app = launch("dark")
        let tabs = app
        XCTAssertTrue(tabs.buttons["home-tab-chats"].waitForExistence(timeout: 10))
        tabs.buttons["home-tab-stash"].tap()
        let field = app.textFields["stash-quick-input"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(field.frame.maxY, tabs.buttons["home-tab-stash"].frame.minY)
        field.tap(); field.typeText("Pocket keeps this idea")
        XCTAssertTrue(app.buttons["stash-save"].isHittable)
        capture("pocket-05-dark-keyboard", app)
        app.buttons["stash-save"].tap()
        XCTAssertTrue(app.staticTexts["Pocket keeps this idea"].firstMatch.waitForExistence(timeout: 5))
    }

    func testLargeTextAndCustomReducedEffectsKeepControlsReachable() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "settings", "--large-text-reduced-effects", "-appearance", "light", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.staticTexts["管理"].firstMatch.waitForExistence(timeout: 10))
        capture("pocket-06-accessible-settings", app)
        app.buttons["pocket-segment-2"].firstMatch.tap()
        let tutorial = app.staticTexts["使用教程"]
        for _ in 0..<10 { if tutorial.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(tutorial.isHittable); tutorial.tap()
        XCTAssertTrue(app.staticTexts["把 Codex 装进口袋"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tutorial-next"].isHittable)
        capture("pocket-07-accessible-tutorial", app)
        app.buttons["tutorial-skip"].tap()
        app.buttons["home-tab-stash"].tap()
        XCTAssertTrue(app.textFields["stash-quick-input"].waitForExistence(timeout: 5))
        capture("pocket-08-accessible-floating-bar", app)
    }

    func testNativeModelPickerAndNoteReferenceList() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "chat", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let composer = app.textViews["conversation-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        app.buttons["conversation-menu"].tap()
        let modelAction = app.descendants(matching: .any).matching(identifier: "pocket-menu-panel").firstMatch.buttons["模型与思考"]
        XCTAssertTrue(modelAction.waitForExistence(timeout: 5)); modelAction.tap()
        let picker = app.buttons["conversation-model-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5)); picker.tap()
        let option = app.buttons["conversation-model-option-fixture-model"]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        XCTAssertTrue(option.isSelected)
        let panel = app.descendants(matching: .any).matching(identifier: "pocket-sheet-bounds").firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(panel.frame.width, min(360, app.frame.width - 16), accuracy: 1)
        capture("pocket-09-model-picker", app)
        option.tap()
        let done = app.buttons["完成"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        app.buttons["添加与设置"].tap(); app.buttons["引用灵感"].tap()
        let note = app.staticTexts["周末去看展"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertEqual(panel.frame.width, min(360, app.frame.width - 16), accuracy: 1)
        capture("pocket-10-note-picker", app)
        note.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, "[Stash #2]")
    }

    func testStashEditorKeepsItsAnchoredAIAndModelMenus() {
        let app = launch("light")
        XCTAssertTrue(app.buttons["home-tab-stash"].waitForExistence(timeout: 10))
        app.buttons["home-tab-stash"].tap()
        let welcome = app.buttons["stash-welcome-dismiss"]
        if welcome.exists {
            let widget = app.buttons["stash-add-widget"]
            XCTAssertTrue(widget.isHittable); widget.tap()
            XCTAssertTrue(app.otherElements["stash-home-screen-help"].waitForExistence(timeout: 5))
            capture("pocket-stash-widget-instructions", app)
            app.buttons["知道了"].firstMatch.tap()
            app.buttons["stash-add-control"].tap()
            XCTAssertTrue(app.otherElements["stash-control-center-help"].waitForExistence(timeout: 5))
            capture("pocket-stash-control-instructions", app)
            app.buttons["知道了"].firstMatch.tap()
            welcome.tap()
        }
        let note = app.buttons["stash-row-2"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5)); note.tap()
        let ai = app.buttons["stash-ai"]
        XCTAssertTrue(ai.waitForExistence(timeout: 5))
        capture("pocket-stash-editor", app)
        let anchor = ai.frame
        ai.tap()
        let models = app.buttons["stash-ai-model"]
        XCTAssertTrue(models.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(models.frame.maxY, anchor.minY)
        capture("pocket-stash-ai-menu", app)
        models.tap()
        let defaultModel = app.buttons["stash-ai-model:default"]
        XCTAssertTrue(defaultModel.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(defaultModel.frame.maxY, anchor.minY)
        capture("pocket-stash-ai-model-menu", app)
        defaultModel.tap()
        XCTAssertTrue(ai.waitForExistence(timeout: 5)); XCTAssertTrue(ai.isHittable)
        app.buttons["stash-remind-open"].tap()
        XCTAssertTrue(app.buttons["stash-remind-custom"].waitForExistence(timeout: 5))
        capture("pocket-stash-reminder-sheet", app)
        app.buttons["pocket-back"].firstMatch.tap()
        XCTAssertTrue(ai.isHittable)
    }

    private func launch(_ appearance: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "home", "--usage-fixture", "-appearance", appearance, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        return app
    }
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
