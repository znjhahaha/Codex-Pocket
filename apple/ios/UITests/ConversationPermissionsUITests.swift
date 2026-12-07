import XCTest

final class ConversationPermissionsUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testAdvertisedChoicesKeepDisabledReasonAndFullAccessRequiresConfirmation() {
        let app = openPermissions()
        XCTAssertTrue(app.staticTexts["当前原生协议未提供自动审批"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["permission-preset:auto"].isEnabled)
        chooseFull(app)
        let confirmation = app.staticTexts["授予完全访问权限？"]
        let grant = app.buttons["授予完全访问权限"]
        XCTAssertTrue(grant.waitForExistence(timeout: 3))
        capture("permissions-01-confirmation", app)
        app.buttons["取消"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 3))
        XCTAssertTrue(current(app, contains: "请求批准"))
        chooseFull(app)
        XCTAssertTrue(grant.waitForExistence(timeout: 3))
        grant.tap()
        XCTAssertTrue(current(app, contains: "完全访问权限"))
        capture("permissions-02-adopted", app)
    }
    func testUncertainWriteCannotBeRepeatedByRefresh() {
        let app = openPermissions(["--permission-uncertain"])
        chooseFull(app); app.buttons["授予完全访问权限"].tap()
        XCTAssertTrue(app.staticTexts["permission-uncertain"].waitForExistence(timeout: 5))
        let refresh = app.buttons["permission-refresh"]
        for _ in 0..<4 { if refresh.isHittable { break }; app.otherElements["pocket-sheet-panel"].swipeUp() }
        XCTAssertTrue(refresh.isHittable)
        refresh.tap()
        XCTAssertTrue(app.staticTexts["permission-uncertain"].exists)
        XCTAssertTrue(current(app, contains: "请求批准"))
        XCTAssertFalse(app.buttons["permission-preset:full"].isEnabled)
        capture("permissions-03-uncertain", app)
    }
    func testMismatchedReadbackShowsActualChoiceAndNeedsDesktopKeepsChoicesVisible() {
        var app = openPermissions(["--permission-readback-mismatch"])
        chooseFull(app); app.buttons["授予完全访问权限"].tap()
        XCTAssertTrue(app.staticTexts["permission-feedback"].waitForExistence(timeout: 5))
        XCTAssertTrue(current(app, contains: "请求批准"))
        app.terminate()
        app = openPermissions(["--permission-needs-desktop"])
        XCTAssertTrue(app.staticTexts["permission-needs-desktop"].waitForExistence(timeout: 5))
        let full = app.buttons["permission-preset:full"]
        XCTAssertTrue(full.exists); XCTAssertFalse(full.isEnabled)
        XCTAssertFalse(app.buttons["授予完全访问权限"].exists)
        capture("permissions-04-needs-desktop", app)
    }
    private func openPermissions(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "chat", "--conversation-permissions-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + extra
        app.launch()
        let menu = app.buttons["conversation-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10)); menu.tap()
        let controls = app.buttons["模型与思考"].firstMatch
        XCTAssertTrue(controls.waitForExistence(timeout: 5)); controls.tap()
        // The composer underneath the sheet has another button with this label.
        let permissions = app.buttons["conversation-permissions-entry"]
        XCTAssertTrue(permissions.waitForExistence(timeout: 5)); permissions.tap()
        XCTAssertTrue(current(app, contains: "请求批准"))
        for id in ["request", "auto", "full"] {
            let preset = app.buttons.matching(identifier: "permission-preset:" + id)
            XCTAssertTrue(preset.firstMatch.waitForExistence(timeout: 5))
            XCTAssertEqual(preset.count, 1, "Each permission choice must retain its own accessibility identity")
        }
        let full = app.buttons["permission-preset:full"]
        XCTAssertTrue(full.waitForExistence(timeout: 5))
        XCTAssertTrue(full.label.contains("完全访问权限"))
        return app
    }
    private func chooseFull(_ app: XCUIApplication) {
        let choice = app.buttons["permission-preset:full"]
        for _ in 0..<4 { if choice.isHittable { break }; app.otherElements["pocket-sheet-panel"].swipeUp() }
        XCTAssertTrue(choice.isHittable); XCTAssertTrue(choice.isEnabled)
        choice.tap()
    }
    private func current(_ app: XCUIApplication, contains text: String) -> Bool {
        let predicate = NSPredicate(format: "identifier == %@ AND (label CONTAINS %@ OR value CONTAINS %@)", "permission-current", text, text)
        return app.descendants(matching: .any).matching(predicate).firstMatch.waitForExistence(timeout: 5)
    }
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name
        attachment.lifetime = .keepAlways; add(attachment)
    }
}
