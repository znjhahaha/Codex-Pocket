import XCTest
@testable import PocketCore

/// Port of Android `CodeComments.kt`: desktop review comments written as standalone `::code-comment{...}` lines.
final class CodeCommentsTests: XCTestCase {
    private func line(_ title: String, file: String = "D:/codex2/source/Result.kt") -> String {
        "::code-comment{title=\"\(title)\" body=\"观察到 {旧值}。\" file=\"\(file)\" start=389 end=396 priority=2}"
    }

    private func comments(_ source: String) -> [CodeComment] {
        guard let parts = CodeComments.split(source) else { return [] }
        return parts.flatMap { part -> [CodeComment] in
            if case .group(let list) = part { return list }
            return []
        }
    }

    func testCopyingKeepsTheCommentAsReadableTextInPlace() {
        let source = "先说明。\n\n::code-comment{title=\"[P2] 评审交接使用了当前页面\" body=\"旧截图被标成另一页。\\n检查 \\\"path\\\" 和 {desktop}。\" file=\"D:/codex2/android/PreviewScreen.kt\" start=389 end=396 priority=2}\n\n再给结果。"
        let copy = CodeComments.copy(source)
        XCTAssertFalse(copy.contains("::code-comment"))
        XCTAssertEqual(copy, "先说明。\n\n[P2] 评审交接使用了当前页面\nD:/codex2/android/PreviewScreen.kt:389–396\n旧截图被标成另一页。\n检查 \"path\" 和 {desktop}。\n\n再给结果。")
    }

    func testFirstAndLaterGroupsStayInTheirOriginalOrder() {
        let source = line("[P2] 第一个") + "\n\n" + line("[P2] 第二个") + "\n\n**中间正文**\n\n" + line("第三个") + "\n\n尾部。"
        guard let parts = CodeComments.split(source) else { return XCTFail("parts") }
        XCTAssertEqual(parts.count, 4)
        if case .group(let first) = parts[0] { XCTAssertEqual(first.map(\.title), ["第一个", "第二个"]) } else { XCTFail("group") }
        if case .prose(let middle) = parts[1] { XCTAssertEqual(middle.trimmingCharacters(in: .whitespacesAndNewlines), "**中间正文**") } else { XCTFail("prose") }
        if case .group(let third) = parts[2] { XCTAssertEqual(third.map(\.title), ["第三个"]) } else { XCTFail("group") }
        if case .prose(let tail) = parts[3] { XCTAssertEqual(tail.trimmingCharacters(in: .whitespacesAndNewlines), "尾部。") } else { XCTFail("prose") }
    }

    func testMarkdownCodeExamplesAndQuotedExamplesStayLiteral() {
        let example = line("代码示例")
        let backtick = "`"
        let fence = String(repeating: backtick, count: 3)
        let source = [
            "行内 " + backtick + example + backtick,
            "多行 " + String(repeating: backtick, count: 2) + "\n" + example + "\n" + String(repeating: backtick, count: 2),
            fence + "text\n" + example + "\n" + fence,
            "~~~text\n" + example + "\n~~~",
            "    \(example)",
            "> 引用\n\(example)",
        ].joined(separator: "\n\n")
        XCTAssertNil(CodeComments.split(source))
        XCTAssertEqual(CodeComments.copy(source), source)
        guard let parts = CodeComments.split(source + "\n\n" + line("真的评论")) else { return XCTFail("parts") }
        if case .prose(let first) = parts.first {
            XCTAssertEqual(first.trimmingCharacters(in: .newlines), source)
        } else { XCTFail("prose") }
        if case .group(let last) = parts.last { XCTAssertEqual(last.map(\.title), ["真的评论"]) } else { XCTFail("group") }
    }

    func testBackslashesInWindowsPathsAreNotTextEscapesAndSameNamesUseTheirParents() {
        let raw = "D:\\test\\notes\\Result.kt"
        let escaped = "D:\\\\src\\\\notes\\\\Result.kt"
        let source = line("[P2] 测试路径", file: raw) + "\r\n" + line("[P2] 源码路径", file: escaped)
        let list = comments(source)
        XCTAssertEqual(list.map(\.file), ["D:\\test\\notes\\Result.kt", "D:\\src\\notes\\Result.kt"])
        XCTAssertEqual(CodeComments.fileLabels(list), ["test/notes/Result.kt", "src/notes/Result.kt"])
        XCTAssertEqual(CodeComments.fileLabels(Array(list.prefix(1))), ["Result.kt"])
    }

    func testMalformedOrIncompleteStreamNeverEatsProseOrLaterValidComments() {
        let partial = "::code-comment{title=\"还未结束\" body=\"带 {括号} 的字面 ::codex-file-citation{path=\\\"example\\\"}"
        let invalid = line("非法行号").replacingOccurrences(of: "end=396", with: "end=1")
        let unchanged = "开头\n\n\(partial)\n独立正文\n\n\(invalid)"
        XCTAssertNil(CodeComments.split(unchanged))
        XCTAssertEqual(CodeComments.copy(unchanged), unchanged)
        guard let parts = CodeComments.split(unchanged + "\n\n" + line("完整评论")) else { return XCTFail("parts") }
        if case .group(let last) = parts.last { XCTAssertEqual(last.map(\.title), ["完整评论"]) } else { XCTFail("group") }
        XCTAssertNil(CodeComments.split(line("后面还有文字") + " 不应删除的正文"))
    }

    func testQuotedAttributesCanContainAnotherDirectiveWithoutCreatingAGroup() {
        let inner = line("只是正文里的示例")
        let literal = inner.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "::code-comment{body=\"字面示例：\\n\(literal)\" file=\"src/Test.kt\" title=\"[P3] 正文\"}"
        let list = comments(source)
        XCTAssertEqual(list.count, 1)
        let comment = list.first
        XCTAssertEqual(comment?.priority, 3)
        XCTAssertEqual(comment?.title, "正文")
        XCTAssertEqual(comment?.body, "字面示例：\n\(inner)")
        XCTAssertNil(comment?.lines)
    }

    func testLinesAndCopyText() {
        let comment = CodeComment(title: "标题", body: "说明", file: "a.swift", start: 3, end: 5, priority: 1)
        XCTAssertEqual(comment.lines, "3–5")
        XCTAssertEqual(comment.copyText, "[P1] 标题\na.swift:3–5\n说明")
        let single = CodeComment(title: "标题", body: "说明", file: "a.swift", start: 3, end: 3)
        XCTAssertEqual(single.lines, "3")
        XCTAssertEqual(single.copyText, "标题\na.swift:3\n说明")
        let plain = CodeComment(title: "标题", body: "说明", file: "a.swift")
        XCTAssertNil(plain.lines)
        XCTAssertEqual(plain.copyText, "标题\na.swift\n说明")
    }
}
