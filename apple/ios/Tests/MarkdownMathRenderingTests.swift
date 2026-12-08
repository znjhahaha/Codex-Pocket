import XCTest
import PocketCore
@testable import CodexPocket

final class MarkdownMathRenderingTests: XCTestCase {
    func testOptionalRowSpacingIsNotDrawnAsMathematicalText() async throws {
        let latex = #"\begin{cases}x^2&x>0\\[2mm]0&x\leq0\end{cases}"#
        let plain = latex.replacingOccurrences(of: "[2mm]", with: "")
        let spaced = await MarkdownMathRenderer.shared.image(MarkdownFormula(latex: latex, source: latex, display: true), size: 16, dark: false, width: 1000)
        let normal = await MarkdownMathRenderer.shared.image(MarkdownFormula(latex: plain, source: plain, display: true), size: 16, dark: false, width: 1000)
        XCTAssertEqual(try XCTUnwrap(spaced).image.size.width, try XCTUnwrap(normal).image.size.width, accuracy: 0.5)
    }
    func testAlignedBoxedAndInlineFormulaeProduceNativePixels() async {
        for latex in [#"\begin{aligned}F(4,5)&=\max\{33,22+16\}\\&=38\end{aligned}"#,
                      #"\boxed{x^*=(1,1,0,1),\quad W=5,\quad V=38}"#,
                      #"\frac{1}{2}"#, #"\begin{pmatrix}a&b\\c&d\end{pmatrix}"#, #"\sum_{i=1}^n i"#, #"\text{容量}=5"#, "α+β=γ"] {
            let result = await MarkdownMathRenderer.shared.image(MarkdownFormula(latex: latex, source: latex, display: true), size: 16, dark: false, width: 1000)
            XCTAssertNotNil(result, latex)
            XCTAssertGreaterThan(result?.image.size.width ?? 0, 5)
            XCTAssertGreaterThan(result?.image.size.height ?? 0, 5)
        }
    }
    func testInvalidAndIncompleteFormulaeKeepReadableSource() async {
        let result = await MarkdownMathRenderer.shared.text(#"前 \(\unknownPocketCommand{x}\) 后"#, size: 16, dark: false, width: 300)
        let text = result.runs.compactMap { run -> String? in if case .text(let value) = run { return String(value.characters) }; return nil }.joined()
        XCTAssertTrue(text.contains(#"\unknownPocketCommand{x}"#)); XCTAssertTrue(text.contains("后"))
        let pending = await MarkdownMathRenderer.shared.image(MarkdownFormula(latex: "x", source: #"\(x"#, display: false, complete: false), size: 16, dark: false, width: 300)
        XCTAssertNil(pending)
    }
    func testInlineFormulaFitsNarrowCellAndKeepsSurroundingEmphasis() async {
        let result = await MarkdownMathRenderer.shared.text(#"**前 \(a+b+c+d+e+f+g+h\) 后**"#, size: 24, dark: true, width: 90)
        for run in result.runs {
            switch run {
            case .formula(let value, _): XCTAssertLessThanOrEqual(value.image.size.width, 90)
            case .text(let value): XCTAssertTrue(value.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
            }
        }
    }
}
