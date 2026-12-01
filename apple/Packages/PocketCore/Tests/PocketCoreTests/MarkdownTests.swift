import XCTest
@testable import PocketCore

final class MarkdownTests: XCTestCase {
    func testHeadingDoesNotConsumeFollowingParagraph() {
        XCTAssertEqual(MarkdownDocument.parse("# Heading\nbody\n\nnext"), [.heading(level: 1, text: "Heading"), .paragraph("body"), .paragraph("next")])
    }
    func testFencedCodePreservesBlankLinesAndStreamingTail() {
        XCTAssertEqual(MarkdownDocument.parse("~~~swift\nlet x = 1\n\n# code"), [.code(language: "swift", text: "let x = 1\n\n# code")])
    }
    func testPipeTableRespectsEscapesAndInlineCode() {
        XCTAssertEqual(MarkdownDocument.parse("| Key | Value |\n| :--- | ---: |\n| a\\|b | `x|y` |"), [.table(headers: ["Key", "Value"], rows: [["a|b", "`x|y`"]], alignment: [-1, 1])])
    }
    func testListsAndImagesKeepReadableContent() {
        XCTAssertEqual(MarkdownDocument.parse("- [x] done\n  2. next\n![Figure](https://example.org/a.png)"), [.list(marker: "-", text: "done", depth: 0, checked: true), .list(marker: "2.", text: "next", depth: 1, checked: nil), .image(label: "Figure", url: "https://example.org/a.png")])
    }
    func testQuotedLinesRemainOneBlock() {
        XCTAssertEqual(MarkdownDocument.parse("> one\n> two\n\nafter"), [.quote("one\ntwo"), .paragraph("after")])
    }
    func testTableKeepsLiteralWindowsPaths() {
        XCTAssertEqual(MarkdownDocument.cells(#"| C:\Projects | a\|b |"#), [#"C:\Projects"#, "a|b"])
    }
    func testWindowsNewlinesDoNotLeakIntoCodeOrHeading() {
        XCTAssertEqual(MarkdownDocument.parse("# Title\r\n```swift\r\nlet a = 1\r\n```"), [.heading(level: 1, text: "Title"), .code(language: "swift", text: "let a = 1")])
    }
}
