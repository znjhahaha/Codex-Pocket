import XCTest
@testable import PocketCore

final class MarkdownMathTests: XCTestCase {
    func testFourDelimitersAndCurrency() {
        let parts = MarkdownMath.inline(#"行内 \(x_i\)、$\frac12$、$$y^2$$、\[z\]；$5 和 $10"#)
        XCTAssertEqual(parts.compactMap(\.formula).map(\.latex), ["x_i", #"\frac12"#, "y^2", "z"])
        XCTAssertTrue(parts.contains(.text("；$5 和 $10")))
    }
    func testCodeLinksAndEscapesAreNotFormulae() {
        let input = #"`\(code\)` ``$code$`` [网页](https://example.org/$x$) <$mail@example.org> \$5"#
        XCTAssertEqual(MarkdownMath.inline(input), [.text(input)])
    }
    func testAlignedBlockKeepsEveryRowAndFollowingProse() {
        let input = "最后状态\n\\[\n\\begin{aligned}\nF&=33\\\\\n&=38\n\\end{aligned}\n\\]\n后文"
        let blocks = MarkdownDocument.parse(input)
        XCTAssertEqual(blocks.count, 3)
        guard case .math(let formula) = blocks[1] else { return XCTFail("Missing native formula") }
        XCTAssertEqual(formula.latex, "\\begin{aligned}\nF&=33\\\\\n&=38\n\\end{aligned}")
        XCTAssertTrue(formula.complete)
        XCTAssertEqual(blocks[2], .paragraph("后文"))
    }
    func testStreamingAndCodeKeepSource() {
        let source = "\\[\n\\frac{1}{"
        guard case .math(let formula) = MarkdownDocument.parse(source).first else { return XCTFail("Missing pending formula") }
        XCTAssertFalse(formula.complete)
        XCTAssertEqual(formula.source, source)
        XCTAssertEqual(MarkdownDocument.parse("```latex\n\\[x\\]\n```"), [.code(language: "latex", text: #"\[x\]"#)])
    }
    func testFormulaRowsInTablesKeepTexLineBreaks() {
        XCTAssertEqual(MarkdownDocument.cells(#"| \(\begin{matrix}a\\b\end{matrix}\) |"#), [#"\(\begin{matrix}a\\b\end{matrix}\)"#])
    }
    func testComparisonTextDoesNotHideFollowingInlineMath() {
        XCTAssertEqual(MarkdownMath.inline(#"x < y，结果 \(F(x)\) > 0"#).compactMap(\.formula).map(\.latex), ["F(x)"])
    }
    func testMathFenceIsRenderedWhileLatexFenceStaysCode() {
        guard case .math(let formula) = MarkdownDocument.parse("```math\nx^2\n```").first else { return XCTFail("Missing math fence") }
        XCTAssertEqual(formula.latex, "x^2"); XCTAssertTrue(formula.complete)
        XCTAssertEqual(MarkdownDocument.parse("```latex\nx^2\n```"), [.code(language: "latex", text: "x^2")])
    }
}
