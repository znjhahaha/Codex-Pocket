import XCTest

final class AssistantFlowUITests: XCTestCase {
    func testTaskContinuationDraftSurvivesNavigation() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "assistant", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["assistant-title-menu"].waitForExistence(timeout: 10))
        app.buttons["assistant-title-menu"].tap()
        let tasks = app.staticTexts["工作与计划"]
        XCTAssertTrue(tasks.waitForExistence(timeout: 5)); tasks.tap()
        let task = app.staticTexts["检查 Pocket 的日常使用流程"]
        XCTAssertTrue(task.waitForExistence(timeout: 5)); task.tap()
        let composer = app.textViews["assistant-task-followup"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: composer)
        waitForExpectations(timeout: 5)
        for _ in 0..<4 { if composer.isHittable { break }; app.swipeUp() }
        composer.tap(); composer.typeText("Keep this task follow-up")
        capture("assistant-task-continuation", app)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(task.waitForExistence(timeout: 5)); task.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        let saved = NSPredicate(format: "value == %@", "Keep this task follow-up")
        expectation(for: saved, evaluatedWith: composer)
        waitForExpectations(timeout: 5)
        for _ in 0..<4 { if composer.isHittable { break }; app.swipeUp() }
        capture("assistant-task-memory-and-restored-draft", app)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
