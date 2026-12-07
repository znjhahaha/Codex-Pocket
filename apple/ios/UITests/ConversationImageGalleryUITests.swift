import XCTest
import UIKit

final class ConversationImageGalleryUITests: XCTestCase {
    private func launch(_ fixture: String = "gallery") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-fixture", fixture, "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        return app
    }

    func testMessageOpensAtTappedPhotoAndPagesWithinMessage() {
        let app = launch("gallery-message")
        let expand = app.buttons["image-deck-toggle-message"]
        XCTAssertTrue(expand.waitForExistence(timeout: 10)); expand.tap()
        assertExpanded(expand, in: app)
        let thumbnail = app.buttons["gallery-thumbnail-message-2"]
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10))
        thumbnail.tap()
        assertPage(2, of: 3, channel: 1, in: app)
        capture("gallery-message-02-green", app)
        app.swipeLeft()
        assertPage(3, of: 3, channel: 2, in: app)
        app.swipeLeft()
        assertPage(3, of: 3, channel: 2, in: app)
        app.swipeRight()
        assertPage(2, of: 3, channel: 1, in: app)
        app.swipeRight()
        assertPage(1, of: 3, channel: 0, in: app)
        app.buttons["gallery-close"].tap()
        XCTAssertTrue(app.textViews["conversation-composer"].waitForExistence(timeout: 5))
        XCTAssertTrue(thumbnail.isHittable)
    }

    func testExpandedMessageThumbnailsDrawBeforeOpeningAndAfterCollapsing() {
        let app = launch("gallery-message")
        let toggle = app.buttons["image-deck-toggle-message"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.tap()
        assertExpanded(toggle, in: app)
        for index in 1...3 { assertThumbnail(index, channel: index - 1, in: app) }
        capture("gallery-message-expanded-before-opening", app)
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "图片已收起")
        toggle.tap()
        assertExpanded(toggle, in: app)
        for index in 1...3 { assertThumbnail(index, channel: index - 1, in: app) }
        capture("gallery-message-expanded-again", app)
    }

    private func assertExpanded(_ toggle: XCUIElement, in app: XCUIApplication,
                                file: StaticString = #filePath, line: UInt = #line) {
        let expanded = NSPredicate(format: "value == %@", "图片已展开")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expanded, object: toggle)], timeout: 5),
                       .completed, file: file, line: line)
        XCTAssertFalse(app.buttons["gallery-close"].exists, "展开按钮不能被图片的点击范围覆盖", file: file, line: line)
    }

    private func assertThumbnail(_ number: Int, channel: Int, in app: XCUIApplication,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let thumbnail = app.buttons["gallery-thumbnail-message-\(number)"]
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10), file: file, line: line)
        let painted = NSPredicate { _, _ in
            guard thumbnail.isHittable, let image = thumbnail.screenshot().image.cgImage,
                  let pixel = image.cropping(to: CGRect(x: CGFloat(image.width / 2), y: CGFloat(image.height / 2), width: 1, height: 1)) else { return false }
            var rgba = [UInt8](repeating: 0, count: 4)
            return rgba.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
                context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                let rgb = Array(bytes.prefix(3)).map { Int($0) }
                return rgb[channel] > 120 && rgb[channel] > rgb[(channel + 1) % 3] + 45 && rgb[channel] > rgb[(channel + 2) % 3] + 45
            }
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: painted, object: nil)], timeout: 5), .completed,
                       file: file, line: line)
    }

    func testViewedToolExpandsIntoThreeTilesAndOpensThird() {
        let app = launch()
        let tiles = expandTool(in: app)
        capture("gallery-main-tool-strip", app)
        tiles[2].tap()
        assertPage(3, of: 3, channel: 2, in: app)
        app.buttons["gallery-close"].tap()
        XCTAssertTrue(tiles[2].isHittable)
        let header = app.buttons["viewed-images-tool"]
        header.tap()
        XCTAssertFalse(tiles[0].exists)
    }

    func testChildToolOpensRenewedPhotoAndReturnsToExpandedTool() {
        let app = launch()
        let menu = app.buttons["conversation-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        app.buttons["子任务"].tap()
        app.staticTexts["Ada"].tap()
        let tiles = expandTool(in: app)
        capture("gallery-child-tool-strip", app)
        let thumbnail = tiles[1]
        thumbnail.tap()
        assertPage(2, of: 3, channel: 0, in: app)
        app.swipeRight()
        assertPage(1, of: 3, channel: 2, in: app)
        capture("gallery-child-tool-01-blue", app)
        app.buttons["gallery-close"].tap()
        XCTAssertTrue(app.staticTexts["Ada"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(thumbnail.isHittable)
        XCTAssertFalse(app.textViews["conversation-composer"].isHittable)
    }

    private func expandTool(in app: XCUIApplication) -> [XCUIElement] {
        let process = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "process:")).firstMatch
        if process.waitForExistence(timeout: 2), process.value as? String == "已折叠" { process.tap() }
        let title = app.buttons["viewed-images-tool"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.label, "已查看 3 张图像")
        let tiles = (1...3).map { app.buttons["gallery-thumbnail-tool-\($0)"] }
        XCTAssertFalse(tiles[0].exists)
        title.tap()
        for tile in tiles {
            XCTAssertTrue(tile.waitForExistence(timeout: 10))
            XCTAssertTrue(tile.isHittable)
        }
        let first = tiles[0].frame
        XCTAssertGreaterThan(first.width, 44)
        XCTAssertEqual(first.width, first.height, accuracy: 1)
        for pair in zip(tiles, tiles.dropFirst()) {
            let next = pair.1.frame
            XCTAssertEqual(next.minY, first.minY, accuracy: 1)
            XCTAssertEqual(next.size.width, first.size.width, accuracy: 1)
            XCTAssertEqual(next.size.height, first.size.height, accuracy: 1)
            XCTAssertGreaterThan(next.minX, pair.0.frame.maxX)
        }
        return tiles
    }

    private func assertPage(_ number: Int, of total: Int, channel: Int, in app: XCUIApplication,
                            file: StaticString = #filePath, line: UInt = #line) {
        let counter = app.staticTexts["gallery-position"]
        let matches = NSPredicate(format: "exists == true AND label == %@", "\(number) / \(total)")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: matches, object: counter)], timeout: 5),
                       .completed, file: file, line: line)
        // Read the displayed pixels too: a correct counter can accompany a stale or blank page.
        let displaysPhoto = NSPredicate { _, _ in
            guard let image = app.screenshot().image.cgImage,
                  let pixel = image.cropping(to: CGRect(x: CGFloat(image.width / 2), y: CGFloat(image.height / 2), width: 1, height: 1)) else { return false }
            var rgba = [UInt8](repeating: 0, count: 4)
            return rgba.withUnsafeMutableBytes { bytes in
                guard let ctx = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
                ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                let rgb = Array(bytes.prefix(3)).map { Int($0) }
                return rgb[channel] > 120 && rgb[channel] > rgb[(channel + 1) % 3] + 45 && rgb[channel] > rgb[(channel + 2) % 3] + 45
            }
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: displaysPhoto, object: nil)], timeout: 5),
                       .completed, file: file, line: line)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
