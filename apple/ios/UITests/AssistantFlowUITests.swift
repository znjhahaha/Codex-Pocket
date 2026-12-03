import XCTest

final class AssistantFlowUITests: XCTestCase {
    private func launchControls(mismatch: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "assistant", "--assistant-controls-fixture", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        if mismatch { app.launchArguments.append("--assistant-folder-mismatch") }
        app.launch()
        XCTAssertTrue(app.buttons["assistant-title-menu"].waitForExistence(timeout: 10))
        app.buttons["assistant-title-menu"].tap()
        return app
    }
    private func openFolder(_ app: XCUIApplication) -> XCUIElement {
        let settings = app.staticTexts["助理设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5)); settings.tap()
        let folder = app.buttons["assistant-default-folder"]
        XCTAssertTrue(folder.waitForExistence(timeout: 5)); folder.tap()
        let path = app.textFields["assistant-folder-path"]
        XCTAssertTrue(path.waitForExistence(timeout: 5)); return path
    }
    private func replaceFolder(_ field: XCUIElement, with value: String) {
        let old = field.value as? String ?? ""
        // The visible trailing padding must focus the native field too.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + value + "\n")
        XCTAssertEqual(field.value as? String, value)
    }
    func testDefaultFolderSaveRequiresReadback() {
        let app = launchControls(), path = openFolder(app)
        XCTAssertEqual(path.value as? String, "/Users/pocket/Conversations")
        replaceFolder(path, with: "/Users/pocket/Chosen")
        capture("assistant-default-folder-editor", app)
        app.buttons["assistant-folder-save"].tap()
        XCTAssertTrue(app.buttons["assistant-default-folder"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["/Users/pocket/Chosen"].waitForExistence(timeout: 5))
        capture("assistant-default-folder-readback", app)
    }
    func testDifferentFolderReadbackKeepsEditorOpenWithoutResubmission() {
        let app = launchControls(mismatch: true), path = openFolder(app)
        replaceFolder(path, with: "/Users/pocket/Chosen")
        app.buttons["assistant-folder-save"].tap()
        XCTAssertTrue(app.buttons["assistant-folder-readback"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["assistant-folder-feedback"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["assistant-folder-save"].exists)
        XCTAssertEqual(path.value as? String, "/Users/pocket/Chosen")
        XCTAssertFalse(path.isEnabled)
        path.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        capture("assistant-default-folder-awaiting-readback", app)
    }
    func testFolderPaddingSharesCallerFocusAndPreservesSelection() {
        let app = launchControls(), path = openFolder(app)
        let original = "/Users/pocket/Conversations"
        let keyboard = app.keyboards.firstMatch
        for point in [CGVector(dx: 0.95, dy: 0.5), CGVector(dx: 0.05, dy: 0.5),
                      CGVector(dx: 0.5, dy: 0.1), CGVector(dx: 0.5, dy: 0.9)] {
            path.coordinate(withNormalizedOffset: point).tap()
            XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
            path.typeText("\n")
            // onSubmit clears the caller's editingPath, not a second focus state.
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
            XCTAssertEqual(path.value as? String, original)
        }
        path.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        for _ in original { app.typeKey(.rightArrow, modifierFlags: []) }
        for _ in 0..<3 { app.typeKey(.leftArrow, modifierFlags: [.shift]) }
        // A padding tap while editing must not reset the native selection.
        path.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        path.typeText("XYZ\n")
        XCTAssertEqual(path.value as? String, String(original.dropLast(3)) + "XYZ")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
    }
    func testExpiredOneShotEditorRetainsTimeWhileChangingPrompt() {
        let app = launchControls()
        let schedules = app.staticTexts["计划与提醒"]
        XCTAssertTrue(schedules.waitForExistence(timeout: 5)); schedules.tap()
        XCTAssertTrue(app.buttons["编辑"].waitForExistence(timeout: 5)); app.buttons["编辑"].tap()
        XCTAssertTrue(app.staticTexts["编辑定时事项"].firstMatch.waitForExistence(timeout: 5))
        let prompt = app.textViews["schedule-prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        XCTAssertEqual(prompt.value as? String, "整理昨天的项目记录")
        prompt.tap(); prompt.typeText(" archive detail")
        app.buttons["schedule-keyboard-done"].tap()
        let preserved = app.staticTexts["schedule-retains-expired-time"]
        for _ in 0..<5 { if preserved.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(preserved.exists)
        capture("assistant-expired-one-shot-editor", app)
        let missed = app.buttons["schedule-missed-policy"]
        for _ in 0..<6 { if missed.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(missed.isHittable); missed.tap()
        app.buttons["补执行一次"].tap()
        let save = app.buttons["schedule-save"]
        for _ in 0..<6 { if save.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(save.isHittable); save.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "archive detail")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["错过后补执行一次"].waitForExistence(timeout: 5))
        capture("assistant-expired-one-shot-saved", app)
    }
    func testTaskContinuationDraftSurvivesNavigation() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "assistant", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["assistant-title-menu"].waitForExistence(timeout: 10))
        app.buttons["assistant-title-menu"].tap()
        let tasks = app.staticTexts["工作对话"]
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
        app.buttons["pocket-back"].firstMatch.tap()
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
