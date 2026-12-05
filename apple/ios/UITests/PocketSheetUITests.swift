import XCTest

final class PocketSheetUITests: XCTestCase {
    func testSheetKeepsItsWidthAndDismissesFromHeaderOrOutside() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", "chat", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let editor = app.textViews["conversation-composer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let panel = app.descendants(matching: .any).matching(identifier: "pocket-sheet-bounds").firstMatch
        func open() {
            app.buttons["composer-add"].tap()
            app.buttons["引用灵感"].tap()
            XCTAssertTrue(panel.waitForExistence(timeout: 5))
            XCTAssertEqual(panel.frame.width, min(360, app.frame.width - 16), accuracy: 1)
        }
        open()
        let start = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 100)))
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(editor.isHittable)
        open()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(editor.isHittable)
    }
}
