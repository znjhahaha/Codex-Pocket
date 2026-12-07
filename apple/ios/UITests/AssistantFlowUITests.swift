import XCTest
import Vision

final class AssistantFlowUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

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
        // Place the caret beyond the path so deletion starts at its end.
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
        // The field is 328 points wide in the failing run: 5% is 16.4 points,
        // inside the native editor past its 15-point padding. Use the outer 1%.
        for point in [CGVector(dx: 0.99, dy: 0.5), CGVector(dx: 0.01, dy: 0.5),
                      CGVector(dx: 0.5, dy: 0.1), CGVector(dx: 0.5, dy: 0.9)] {
            path.coordinate(withNormalizedOffset: point).tap()
            XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
            path.typeText("\n")
            // onSubmit clears the caller's editingPath, not a second focus state.
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
            XCTAssertEqual(path.value as? String, original)
        }
        path.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        // Select Conversations by touch, keeping the software keyboard present.
        // On iOS 18 hardware arrows hide it; the next touch restores it before
        // delivery, so the old padding coordinate hits the keyboard's "l" key.
        path.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        XCTAssertTrue(keyboard.exists)
        // A padding tap while editing must not reset the native selection.
        capture("assistant-folder-selection-before-padding", app)
        path.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        XCTAssertEqual(path.value as? String, original)
        XCTAssertTrue(keyboard.exists)
        capture("assistant-folder-selection-after-padding", app)
        app.typeText("XYZ\n")
        XCTAssertEqual(path.value as? String, "/Users/pocket/XYZ")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
    }
    func testExpiredOneShotEditorRetainsTimeWhileChangingPrompt() {
        let app = launchControls()
        let schedules = app.staticTexts["计划与提醒"]
        XCTAssertTrue(schedules.waitForExistence(timeout: 5)); schedules.tap()
        XCTAssertTrue(app.buttons["编辑"].waitForExistence(timeout: 5)); app.buttons["编辑"].tap()
        XCTAssertTrue(app.staticTexts["编辑定时事项"].firstMatch.waitForExistence(timeout: 5))
        let prompt = app.textFields["assistant-schedule-prompt"]
        let fields = app.scrollViews["assistant-schedule-fields"]
        let date = app.textFields["assistant-schedule-date"]
        let time = app.textFields["assistant-schedule-time"]
        let zone = app.textFields["assistant-schedule-timezone"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        XCTAssertTrue(fields.waitForExistence(timeout: 5))
        XCTAssertEqual(prompt.value as? String, "整理昨天的项目记录")
        XCTAssertTrue(date.exists); XCTAssertTrue(time.exists); XCTAssertTrue(zone.exists)
        let originalDate = date.value as? String, originalTime = time.value as? String
        XCTAssertFalse(originalDate?.isEmpty ?? true); XCTAssertFalse(originalTime?.isEmpty ?? true)
        XCTAssertEqual(zone.value as? String, "UTC")
        let editedPrompt = "整理昨天的项目记录 archive detail"
        prompt.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        app.typeText(" archive detail")
        XCTAssertEqual(prompt.value as? String, editedPrompt)
        // This form dismisses its keyboard while scrolling; it has no separate
        // keyboard toolbar or retention notice. Verify the retained fields.
        fields.swipeUp()
        XCTAssertEqual(date.value as? String, originalDate)
        XCTAssertEqual(time.value as? String, originalTime)
        XCTAssertEqual(zone.value as? String, "UTC")
        capture("assistant-expired-one-shot-editor", app)
        let missed = app.buttons["assistant-schedule-missed"]
        for _ in 0..<6 { if missed.isHittable { break }; fields.swipeUp() }
        XCTAssertTrue(missed.isHittable); missed.tap()
        let runOnce = app.buttons["补执行一次"]
        for _ in 0..<4 { if runOnce.isHittable { break }; fields.swipeUp() }
        XCTAssertTrue(runOnce.isHittable); runOnce.tap()
        let save = app.buttons["assistant-schedule-save"]
        XCTAssertTrue(save.isHittable); save.tap()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[editedPrompt].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["错过后补执行一次"].waitForExistence(timeout: 5))
        capture("assistant-expired-one-shot-saved", app)
        // The fixture rejects a changed instant (including milliseconds), zone,
        // or write authorization. Reopen to verify the saved form as well.
        app.buttons["编辑"].tap()
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        XCTAssertEqual(prompt.value as? String, editedPrompt)
        XCTAssertEqual(date.value as? String, originalDate)
        XCTAssertEqual(time.value as? String, originalTime)
        XCTAssertEqual(zone.value as? String, "UTC")
        XCTAssertEqual(missed.label, "补执行一次")
        app.buttons["assistant-schedule-cancel"].tap()
    }
    func testTaskContinuationDraftSurvivesNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "assistant", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["assistant-title-menu"].waitForExistence(timeout: 10))
        app.buttons["assistant-title-menu"].tap()
        let tasks = app.staticTexts["工作对话"]
        XCTAssertTrue(tasks.waitForExistence(timeout: 5)); tasks.tap()
        let task = app.staticTexts["检查 Pocket 的日常使用流程"]
        XCTAssertTrue(task.waitForExistence(timeout: 5)); task.tap()
        let panel = app.otherElements["pocket-sheet-panel"]
        let composer = app.textViews["assistant-task-followup"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: composer)
        waitForExpectations(timeout: 5)
        revealFollowup(composer, panel: panel, app: app)
        // The hint is a native drawing, not the TextView's value. Check pixels
        // before and after editing, including restoration without a keystroke.
        XCTAssertTrue(try visibleText(in: composer, name: "assistant-task-placeholder").contains("写下补充要求"))
        composer.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        revealFollowup(composer, panel: panel, app: app)
        composer.typeText("Keep this task follow-up")
        let saved = NSPredicate(format: "value == %@", "Keep this task follow-up")
        expectation(for: saved, evaluatedWith: composer)
        waitForExpectations(timeout: 5)
        revealFollowup(composer, panel: panel, app: app)
        capture("assistant-task-continuation", app)
        try assertFollowupDrawing(composer, name: "assistant-task-typed-editor")
        panel.buttons["pocket-back"].firstMatch.tap()
        XCTAssertTrue(task.waitForExistence(timeout: 5)); task.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        expectation(for: saved, evaluatedWith: composer)
        waitForExpectations(timeout: 5)
        revealFollowup(composer, panel: panel, app: app)
        capture("assistant-task-memory-and-restored-draft", app)
        try assertFollowupDrawing(composer, name: "assistant-task-restored-editor")
    }

    private func revealFollowup(_ editor: XCUIElement, panel: XCUIElement, app: XCUIApplication,
                                file: StaticString = #filePath, line: UInt = #line) {
        let bounds = app.descendants(matching: .any).matching(identifier: "pocket-sheet-bounds").firstMatch
        XCTAssertTrue(bounds.waitForExistence(timeout: 5), file: file, line: line)
        let keyboard = app.keyboards.firstMatch
        func viewport() -> CGRect {
            let frame = bounds.frame.intersection(app.frame)
            let top = max(frame.minY, panel.buttons["pocket-back"].firstMatch.frame.maxY + 8)
            let bottom = keyboard.exists ? min(frame.maxY, keyboard.frame.minY) : frame.maxY
            return CGRect(x: frame.minX, y: top, width: frame.width, height: max(0, bottom - top))
        }
        // isHittable before focus does not guarantee a visible screenshot after
        // the keyboard shrinks this sheet. The failing crop contained W/E/R keys.
        for _ in 0..<4 {
            let visible = viewport(), frame = editor.frame
            if visible.contains(frame), editor.isHittable { break }
            // Drag the page margin, outside the nested native text view, and
            // stay above the keyboard rather than swiping the full AX frame.
            let up = frame.maxY > visible.maxY
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: visible.minX + 8, dy: visible.minY + visible.height * (up ? 0.8 : 0.3)))
            let end = origin.withOffset(CGVector(dx: visible.minX + 8, dy: visible.minY + visible.height * (up ? 0.3 : 0.8)))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        var previousFrame: CGRect?
        var stableSince = Date()
        let visibleAndSettled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let frame = editor.frame
            guard viewport().contains(frame), editor.isHittable else { previousFrame = nil; return false }
            guard previousFrame == frame else {
                previousFrame = frame; stableSince = Date(); return false
            }
            return Date().timeIntervalSince(stableSince) >= 0.3
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [visibleAndSettled], timeout: 5), .completed,
                       "Follow-up editor must be fully visible above the keyboard before OCR", file: file, line: line)
    }

    private func visibleText(in editor: XCUIElement, name: String) throws -> String {
        let screenshot = editor.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    private func assertFollowupDrawing(_ editor: XCUIElement, name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let drawn = try visibleText(in: editor, name: name)
        XCTAssertTrue(drawn.contains("Keep this task follow-up"), "Rendered draft: \(drawn)", file: file, line: line)
        XCTAssertFalse(drawn.contains("写下") || drawn.contains("补充要求"), "Placeholder overlaps the draft: \(drawn)", file: file, line: line)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
