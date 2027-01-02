import XCTest
@testable import PocketCore

final class AnswerDirectivesTests: XCTestCase {
    func testFileCitationsBecomeFilesAndLeaveNoRawDirective() {
        let text = """
        已完成 **10 页实验报告**。

        :codex-file-citation{path="C:/Users/me/out/报告.docx" purpose="output"}

        ::codex-file-citation{path="C:/Users/me/out/图.png" purpose="output"}

        [下载工程](https://example.invalid/a.zip)
        """
        let parsed = AnswerDirectives.parse(text)
        XCTAssertFalse(parsed.text.contains("codex-file-citation"))
        XCTAssertTrue(parsed.text.hasPrefix("已完成 **10 页实验报告**。"))
        XCTAssertTrue(parsed.text.hasSuffix("[下载工程](https://example.invalid/a.zip)"))
        XCTAssertEqual(parsed.files.map(\.name), ["报告.docx", "图.png"])
        XCTAssertEqual(parsed.files.map(\.image), [false, true])
        XCTAssertEqual(parsed.files.first?.path, "C:/Users/me/out/报告.docx")
    }

    func testInlineAndUnknownDirectivesAreStrippedButCodeFencesAreKept() {
        let text = "见文件 :codex-file-citation{path=\"a/b.kt\"} 与 ::codex-git-stage{cwd=\"/x\"}\n```\n:codex-file-citation{path=\"keep\"}\n```"
        let parsed = AnswerDirectives.parse(text)
        XCTAssertEqual(parsed.text, "见文件  与 \n```\n:codex-file-citation{path=\"keep\"}\n```")
        XCTAssertEqual(parsed.files.map(\.name), ["b.kt"])
    }

    func testDuplicatesFoldAndPlainTextIsUntouched() {
        let dup = ":codex-file-citation{path=\"x.md\"}\n:codex-file-citation{path=\"x.md\"}"
        XCTAssertEqual(AnswerDirectives.parse(dup).files.count, 1)
        XCTAssertEqual(AnswerDirectives.parse(dup).text, "")
        let plain = "普通回答，含 {braces} 与 :colon"
        XCTAssertEqual(AnswerDirectives.parse(plain).text, plain)
        // What Codex ends a turn in the browser with is the desktop's to act on, not words of the answer.
        XCTAssertEqual(AnswerDirectives.parse("刚查完。\n::browser-complete{title=\"Checked {current} eligibility\"}\n\n结果在下面。").text, "刚查完。\n\n结果在下面。")
        let fenced = "```\n::browser-complete{title=\"x\"}\n```"
        XCTAssertEqual(AnswerDirectives.parse(fenced).text, fenced)
    }

    func testWindowsPathsAreNamedByTheirLastComponent() {
        let text = ":codex-file-citation{path=\"C:\\Users\\me\\out\\shot.JPG\"}"
        let parsed = AnswerDirectives.parse(text)
        XCTAssertEqual(parsed.text, "")
        XCTAssertEqual(parsed.files, [MentionedFile(name: "shot.JPG", path: "C:\\Users\\me\\out\\shot.JPG", image: true)])
    }
}
