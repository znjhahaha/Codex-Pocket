import XCTest

final class ConversationLayoutUITests: XCTestCase {
    func testHomeGroupsCollapseWithoutChangingTheDirectory() {
        let app = launch("home")
        let chat = app.staticTexts["让灵感收件箱更顺手"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 10))
        let group = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "home-group-", "Pocket")).firstMatch
        XCTAssertTrue(group.exists)
        let groupID = group.identifier
        let fixedGroup = app.buttons[groupID]
        group.tap()
        XCTAssertTrue(fixedGroup.waitForExistence(timeout: 5), "Folding keeps the group header on the home page")
        assertValue("已收起，1 个会话", on: fixedGroup)
        XCTAssertFalse(app.scrollViews["conversation-history"].exists, "A group tap must never open a chat")
        XCTAssertFalse(chat.exists, "Collapsed rows leave the accessible directory")
        fixedGroup.tap()
        assertValue("已展开，1 个会话", on: fixedGroup)
        XCTAssertTrue(chat.waitForExistence(timeout: 5))
        XCTAssertTrue(chat.isHittable)
    }

    func testCreationKeepsRuntimeOptionsBehindTheDirectoryChoice() {
        let app = launch("home")
        let newChat = app.buttons["home-new-chat"]
        XCTAssertTrue(newChat.waitForExistence(timeout: 10)); newChat.tap()
        XCTAssertTrue(app.buttons["project-picker-open"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["project-submit"].isHittable)
        app.buttons["project-picker-open"].tap()
        XCTAssertTrue(app.textFields["project-search"].waitForExistence(timeout: 5))
        let project = app.buttons.containing(.staticText, identifier: "Pocket").firstMatch
        XCTAssertTrue(project.exists); project.tap()
        XCTAssertTrue(app.buttons["project-submit"].isHittable)
    }

    func testHistoryComposerExpandsBackIntoSameDraft() {
        let app = launch("reading")
        let history = app.scrollViews["conversation-history"]
        let chat = app.staticTexts["让灵感收件箱更顺手"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 10)); chat.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        let preview = app.buttons["composer-history-preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "composer-history-preview").count, 1)
        XCTAssertFalse(app.textViews["conversation-composer"].exists, "The retained hidden editor must leave the accessibility tree")
        preview.tap()
        let editor = app.textViews["conversation-composer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(app.textViews.matching(identifier: "conversation-composer").count, 1)
        XCTAssertTrue(app.buttons["composer-add"].exists)
        XCTAssertTrue(app.buttons["composer-send"].exists)
        editor.typeText("Draft survives history")
        attachComposerState(app, stage: "focused-before-history-drag")
        let focusAcknowledged = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "focused=true restoring=false"), object: app.otherElements["composer-surface"])
        XCTAssertEqual(XCTWaiter.wait(for: [focusAcknowledged], timeout: 5), .completed, "The native editor must acknowledge focus before the history drag")
        history.swipeDown()
        let returnedToPreview = preview.waitForExistence(timeout: 5)
        attachComposerState(app, stage: "after-history-drag")
        XCTAssertTrue(returnedToPreview)
        XCTAssertFalse(editor.exists, "A history drag must remove the retained editor from AX again")
        let keyboardHidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [keyboardHidden], timeout: 5), .completed, "Browsing history releases native keyboard focus")
        preview.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Draft survives history")
    }

    private func attachComposerState(_ app: XCUIApplication, stage: String) {
        let composer = app.otherElements["composer-surface"]
        let editor = app.textViews["conversation-composer"]
        let attachment = XCTAttachment(string: "\(stage)\nstate=\(composer.value as? String ?? "missing")\n\(composer.debugDescription)\n" +
            (editor.exists ? editor.debugDescription : "native editor absent") +
            "\n" + app.scrollViews["conversation-history"].debugDescription)
        attachment.name = stage; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func assertValue(_ value: String, on element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 5), .completed, file: file, line: line)
    }
    private func launch(_ fixture: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", fixture, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        return app
    }
}
