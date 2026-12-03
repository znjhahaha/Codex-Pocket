import XCTest

final class ConversationPermissionsUITests: XCTestCase {
    func testAdvertisedChoicesKeepDisabledReasonAndFullAccessRequiresConfirmation() {
        let app = openPermissions()
        XCTAssertTrue(app.staticTexts["当前原生协议未提供自动审批"].firstMatch.waitForExistence(timeout: 5))
        chooseFull(app)
        let confirmation = app.alerts.firstMatch
        let grant = confirmation.buttons["授予完全访问权限"]
        XCTAssertTrue(grant.waitForExistence(timeout: 3))
        capture("permissions-01-confirmation", app)
        confirmation.buttons["取消"].tap()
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
        if !refresh.isHittable { app.swipeUp() }
        refresh.tap()
        XCTAssertTrue(app.staticTexts["permission-uncertain"].exists)
        XCTAssertTrue(current(app, contains: "请求批准"))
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
        XCTAssertTrue(app.staticTexts["完全访问权限"].firstMatch.exists)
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
        let permissions = app.buttons["会话权限"].firstMatch
        XCTAssertTrue(permissions.waitForExistence(timeout: 5)); permissions.tap()
        XCTAssertTrue(app.staticTexts["会话权限"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["完全访问权限"].firstMatch.waitForExistence(timeout: 5))
        return app
    }
    private func chooseFull(_ app: XCUIApplication) {
        let choice = app.staticTexts["完全访问权限"].firstMatch
        if !choice.isHittable { app.swipeUp() }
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
