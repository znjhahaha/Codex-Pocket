import XCTest

final class StashEditingUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "stash", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        // The simulator's XCTest snapshot logging can block its main thread
        // in _os_log_impl_mirror_to_stderr/writev (captured in the CI spindump).
        // Keep assertions, screenshots and test-runner diagnostics; suppress
        // only the launched fixture app's unified-log console mirroring.
        app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable"
        app.launch()
        XCTAssertTrue(app.textFields["stash-quick-input"].waitForExistence(timeout: 10))
        return app
    }

    private func create(_ text: String, title: String, app: XCUIApplication) {
        let quick = app.textFields["stash-quick-input"]
        quick.tap(); quick.typeText(text)
        app.buttons["stash-save"].tap()
        let saved = app.staticTexts[title].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5)); saved.tap()
        XCTAssertTrue(app.buttons["灵感工具"].waitForExistence(timeout: 5))
    }

    private func expect(_ input: XCUIElement, value: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(input.waitForExistence(timeout: 5), file: file, line: line)
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: input)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 5), .completed, file: file, line: line)
    }

    func testCardCenterTapOpensEditorAndHoldSelectsWithoutOpening() {
        let app = launch()
        let welcome = app.buttons["stash-welcome-dismiss"]
        if welcome.exists { welcome.tap() }
        let card = app.buttons["stash-row-2"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        // The failing native run tapped this same point, then stayed in the inbox.
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        expect(app.textViews["stash-editor-prose:0"], value: "周末去看展\n带上相机，记下喜欢的构图。\n#生活")
        XCTAssertTrue(app.buttons["stash-ai"].isHittable)
        XCTAssertTrue(app.buttons["stash-remind-open"].isHittable)
        let completion = app.buttons["stash-editor-done"]
        expect(completion, value: "未完成")
        completion.tap(); expect(completion, value: "已完成")
        completion.tap(); expect(completion, value: "未完成")
        XCTAssertFalse(app.buttons["继续写…"].exists)
        app.buttons["pocket-back"].firstMatch.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.8)
        XCTAssertTrue(app.staticTexts["已选 1 条"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textViews["stash-editor-prose:0"].exists)
        app.buttons["取消选择"].tap()
        card.tap()
        XCTAssertTrue(app.textViews["stash-editor-prose:0"].waitForExistence(timeout: 5))
    }

    func testTaskBoxTapAndHoldStayIndependentFromCardNavigation() {
        let app = launch()
        let welcome = app.buttons["stash-welcome-dismiss"]
        if welcome.exists { welcome.tap() }
        let box = app.buttons["stash-task-1-0"]
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        expect(box, value: "未完成")
        box.tap()
        expect(box, value: "已完成")
        XCTAssertFalse(app.textViews["stash-editor-prose:0"].exists)
        box.press(forDuration: 0.8)
        XCTAssertTrue(app.staticTexts["已选 1 条"].waitForExistence(timeout: 5))
        expect(box, value: "已完成")
        // While selecting, the checkbox selects its card instead of editing Markdown.
        box.tap()
        XCTAssertFalse(app.staticTexts["已选 1 条"].exists)
        expect(box, value: "已完成")
        app.staticTexts["试一下新的手机界面"].firstMatch.tap()
        XCTAssertTrue(app.buttons["stash-ai"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textViews["stash-editor-task:0"].exists)
    }

    private func openMarkdown(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let tools = app.buttons["stash-editor-menu"]
        XCTAssertTrue(tools.waitForExistence(timeout: 5), file: file, line: line)
        tools.tap()
        let panel = app.descendants(matching: .any).matching(identifier: "pocket-menu-panel").firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5), file: file, line: line)
        let edit = panel.buttons["编辑 Markdown"]
        // iOS 18 exposes the row while the menu is still scaling in. Its early
        // hit point landed on Remind/Assistant by the time the tap was delivered.
        var previousFrame: CGRect?
        var stableSince = Date()
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard edit.exists, edit.isHittable else { previousFrame = nil; return false }
            let frame = edit.frame
            guard panel.frame.contains(frame) else { previousFrame = nil; return false }
            guard previousFrame == frame else {
                previousFrame = frame; stableSince = Date(); return false
            }
            return Date().timeIntervalSince(stableSince) >= 0.3
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed,
                       "Markdown menu row must be hittable and stationary", file: file, line: line)
        edit.tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), file: file, line: line)
        return app.textViews["stash-editor-markdown"]
    }

    private func reopenAndCheck(_ title: String, markdown: String, app: XCUIApplication) {
        // Pop the editor so its local body/focus state is discarded. The inbox is
        // refreshed from PocketStore by saveNote; reopening must show that value.
        app.buttons["pocket-back"].firstMatch.tap()
        let saved = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", title.trimmingCharacters(in: .whitespaces))).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5)); saved.tap()
        expect(openMarkdown(app), value: markdown)
    }
    func testAttachmentOnlyNoteAllowsTextBeforeAndAfter() {
        let app = launch()
        let quick = app.textFields["stash-quick-input"]
        quick.tap(); quick.typeText("[sample](1/sample.pdf)"); app.buttons["stash-save"].tap()
        let file = app.staticTexts["sample"].firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 5)); file.tap()
        let before = app.textViews["stash-editor-prose:0"]
        let after = app.textViews["stash-editor-prose:1"]
        expect(before, value: ""); expect(after, value: "")
        before.tap(); before.typeText("caption")
        expect(before, value: "caption")
        let trailing = app.textViews["stash-editor-prose:2"]
        expect(trailing, value: ""); trailing.tap(); trailing.typeText("after")
        expect(trailing, value: "after")
        expect(openMarkdown(app), value: "caption\n[sample](1/sample.pdf)\nafter")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "stash-attachment-caption"; attachment.lifetime = .keepAlways; add(attachment)
        reopenAndCheck("caption", markdown: "caption\n[sample](1/sample.pdf)\nafter", app: app)
    }

    func testEnterMidParagraphKeepsSuffixAndPersistsTypingAfterReturn() {
        let app = launch()
        create("alpha omega", title: "alpha omega", app: app)
        let prose = app.textViews["stash-editor-prose:0"]
        expect(prose, value: "alpha omega")
        prose.tap()
        // The recorded simulator event left Command-Right at the start of this
        // paragraph. Plain cursor keys establish the actual insertion position.
        for _ in 0..<11 { app.typeKey(.rightArrow, modifierFlags: []) }
        for _ in 0..<5 { app.typeKey(.leftArrow, modifierFlags: []) }
        app.typeText("|"); expect(prose, value: "alpha |omega")
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        app.typeText("\n")
        expect(prose, value: "alpha \nomega")
        // No tap: typing must stay after the new newline, before the old suffix.
        app.typeText("beta ")
        expect(prose, value: "alpha \nbeta omega")
        reopenAndCheck("alpha ", markdown: "alpha \nbeta omega", app: app)
    }

    func testFollowCompletedNoteLinkAndReturnToSource() {
        let app = launch()
        create("See", title: "See", app: app)
        let words = app.textViews["stash-editor-prose:0"]
        expect(words, value: "See")
        // Tap inside the line, just beyond the seed text, to place the insertion point at its end.
        words.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        words.typeText(" [[2")
        expect(words, value: "See [[2")
        let suggestion = app.buttons["stash-complete-link-2"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5)); suggestion.tap()
        expect(words, value: "See [[周末去看展]] ")
        let link = app.buttons["stash-linked-note-2"]
        XCTAssertTrue(link.waitForExistence(timeout: 5)); link.tap()
        let heading = app.descendants(matching: .any).matching(identifier: "pocket-navigation-title").firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertEqual(heading.label, "周末去看展")
        expect(app.textViews["stash-editor-prose:0"], value: "周末去看展\n带上相机，记下喜欢的构图。\n#生活")
        let destination = XCTAttachment(screenshot: app.screenshot())
        destination.name = "stash-link-destination"; destination.lifetime = .keepAlways; add(destination)
        app.buttons["pocket-back"].firstMatch.tap()
        expect(words, value: "See [[周末去看展]] ")
    }

    func testEnterContinuesTodoAndTransfersFocusToNewWords() {
        let app = launch()
        // Keep this short title: in the recorded failure its center (73, 190)
        // was outside the checkbox, yet tapping it completed and hid the note.
        create("[] first", title: "first", app: app)
        let first = app.textViews["stash-editor-task:0"]
        expect(first, value: "first"); first.tap()
        for _ in 0..<5 { app.typeKey(.rightArrow, modifierFlags: []) }
        app.typeText("|"); expect(first, value: "first|")
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        app.typeText("\n")
        let next = app.textViews["stash-editor-task:1"]
        expect(next, value: "")
        // This fails if the preceding row remains first responder after Enter.
        app.typeText("second")
        expect(first, value: "first"); expect(next, value: "second")
        reopenAndCheck("first", markdown: "- [ ] first\n- [ ] second", app: app)
    }

    func testShortTodoWordsHoldSelectsAndTapOpensWithoutCompleting() {
        let app = launch()
        create("[] first", title: "first", app: app)
        app.buttons["pocket-back"].firstMatch.tap()
        let words = app.staticTexts["first"].firstMatch
        let box = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "stash-task-", "完成：first")).firstMatch
        expect(box, value: "未完成")
        XCTAssertTrue(words.waitForExistence(timeout: 5))
        words.press(forDuration: 0.8)
        XCTAssertTrue(app.staticTexts["已选 1 条"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textViews["stash-editor-task:0"].exists)
        words.tap()
        XCTAssertTrue(app.staticTexts["已选 1 条"].waitForNonExistence(timeout: 5))
        expect(box, value: "未完成")
        words.tap()
        expect(app.textViews["stash-editor-task:0"], value: "first")
        reopenAndCheck("first", markdown: "- [ ] first", app: app)
    }

    func testEnterMidTodoKeepsSuffixOnNewTaskWhileTyping() {
        let app = launch()
        create("[] alpha omega", title: "alpha omega", app: app)
        let first = app.textViews["stash-editor-task:0"]
        expect(first, value: "alpha omega"); first.tap()
        for _ in 0..<11 { app.typeKey(.rightArrow, modifierFlags: []) }
        for _ in 0..<5 { app.typeKey(.leftArrow, modifierFlags: []) }
        app.typeText("|"); expect(first, value: "alpha |omega")
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        app.typeText("\n")
        let next = app.textViews["stash-editor-task:1"]
        expect(next, value: "omega")
        app.typeText("beta ")
        expect(first, value: "alpha "); expect(next, value: "beta omega")
        reopenAndCheck("alpha ", markdown: "- [ ] alpha \n- [ ] beta omega", app: app)
    }
}
