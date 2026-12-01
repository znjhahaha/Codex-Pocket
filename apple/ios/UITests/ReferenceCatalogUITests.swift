import XCTest

final class ReferenceCatalogUITests: XCTestCase {
    func testNativeCatalogChoosesSkillAndNestedFile() {
        let app = launch()
        openCatalog(app)
        let skill = app.buttons["reference-entry-skill-review"]
        XCTAssertTrue(skill.waitForExistence(timeout: 5))
        capture("references-01-native-catalog", app)
        skill.tap()
        let composer = app.textViews["conversation-composer"]
        XCTAssertTrue((composer.value as? String)?.contains("代码审阅") == true)
        openCatalog(app)
        app.buttons["reference-folder-Sources"].tap()
        let file = app.buttons["reference-entry-file-App.swift"]
        XCTAssertTrue(file.waitForExistence(timeout: 5)); file.tap()
        XCTAssertTrue((composer.value as? String)?.contains("App.swift") == true)
        capture("references-02-draft", app)
    }
    func testPartialCatalogKeepsUnsupportedReasonVisible() {
        let app = launch(["--reference-partial"])
        openCatalog(app)
        XCTAssertTrue(app.staticTexts["reference-truncated"].waitForExistence(timeout: 5))
        let reason = app.staticTexts["reference-plugin-unsupported"]
        if !reason.isHittable { app.swipeUp() }
        XCTAssertTrue(reason.exists)
        XCTAssertFalse(app.buttons["reference-entry-mention-browser"].exists)
        capture("references-03-partial-catalog", app)
    }
    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "chat", "--reference-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + extra
        app.launch()
        XCTAssertTrue(app.textViews["conversation-composer"].waitForExistence(timeout: 10))
        return app
    }
    private func openCatalog(_ app: XCUIApplication) {
        app.buttons["添加与设置"].tap()
        app.buttons["引用文件、技能或插件"].tap()
    }
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name
        attachment.lifetime = .keepAlways; add(attachment)
    }
}
