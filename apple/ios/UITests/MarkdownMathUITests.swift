import XCTest

final class MarkdownMathUITests: XCTestCase {
    func testFormulaeInConversationLightAndDark() {
        for style in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-testing", "--ui-fixture", "markdown-math", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-appearance", style]
            app.launch()
            XCTAssertTrue(app.textViews["conversation-composer"].waitForExistence(timeout: 15))
            let formula = app.scrollViews["markdown-math"].firstMatch
            XCTAssertTrue(formula.waitForExistence(timeout: 10))
            let bottom = XCTAttachment(screenshot: app.screenshot()); bottom.name = "math-\(style)-boxed"; bottom.lifetime = .keepAlways; add(bottom)
            app.scrollViews["conversation-history"].swipeDown()
            let left = app.descendants(matching: .any)["markdown-cell-0-0"].firstMatch
            let right = app.descendants(matching: .any)["markdown-cell-0-1"].firstMatch
            XCTAssertTrue(left.waitForExistence(timeout: 5))
            XCTAssertTrue(right.waitForExistence(timeout: 5))
            XCTAssertEqual(left.frame.minY, right.frame.minY, accuracy: 1)
            XCTAssertEqual(left.frame.height, right.frame.height, accuracy: 1, "Tall formulae must not leave a shorter cell/background beside them")
            let top = XCTAttachment(screenshot: app.screenshot()); top.name = "math-\(style)-aligned"; top.lifetime = .keepAlways; add(top)
            app.terminate()
        }
    }
}
