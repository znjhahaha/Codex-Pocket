import XCTest
@testable import PocketCore

/// Port of Android `ReplySuggestionsTest.kt`: trailing `<reply_suggestion>` lines become chips apart from the reply.
final class ReplySuggestionsTests: XCTestCase {
    func testTrailingSuggestionsAreSplitFromTheReply() {
        let text = "codex2 现在就一个在跑。\n\n<reply_suggestion>跑完了告诉我</reply_suggestion>\n<reply_suggestion>它查出啥了</reply_suggestion>"
        XCTAssertEqual(ReplySuggestions.strip(text), "codex2 现在就一个在跑。")
        XCTAssertEqual(ReplySuggestions.of(text), ["跑完了告诉我", "它查出啥了"])
    }

    func testListMarkersAndMultilineTagsAreTolerated() {
        let text = "好的\n- <reply_suggestion>先跑测试</reply_suggestion>\n2) <reply_suggestion>换个方向</reply_suggestion>"
        XCTAssertEqual(ReplySuggestions.of(text), ["先跑测试", "换个方向"])
        XCTAssertEqual(ReplySuggestions.strip(text), "好的")
    }

    func testASuggestionStillStreamingIsHiddenButNotOffered() {
        for tail in ["<", "<reply_sugg", "<reply_suggestion>跑完", "<reply_suggestion>跑完</reply_sug"] {
            let text = "说完了\n<reply_suggestion>好</reply_suggestion>\n\(tail)"
            XCTAssertEqual(ReplySuggestions.strip(text), "说完了", tail)
            XCTAssertEqual(ReplySuggestions.of(text), ["好"], tail)
        }
    }

    func testTagsInTheMiddleOrAloneStayText() {
        let quoted = "写成 <reply_suggestion>x</reply_suggestion> 这样\n然后继续说明"
        XCTAssertEqual(ReplySuggestions.strip(quoted), quoted)
        XCTAssertEqual(ReplySuggestions.of(quoted), [])
        let alone = "<reply_suggestion>只有建议</reply_suggestion>"
        XCTAssertEqual(ReplySuggestions.strip(alone), alone)
        XCTAssertEqual(ReplySuggestions.strip("普通回复"), "普通回复")
    }

    func testAtMostFourShortOnesAreOffered() {
        let text = "回复\n" + (1...6).map { "<reply_suggestion>选项\($0)</reply_suggestion>" }.joined(separator: "\n") +
            "\n<reply_suggestion>\(String(repeating: "长", count: 81))</reply_suggestion>"
        XCTAssertEqual(ReplySuggestions.of(text), ["选项1", "选项2", "选项3", "选项4"])
    }

    func testOnlyTheCompleteStructuredSuffixAcceptsEscapedSeparators() {
        let body = "路径 `D:\\new\\notes` 和字面量 \\n 保持原样。\n\n```text\nline\\nnext\n```\n正文结束。"
        let text = body + "\\n\\n<reply_suggestion>保留\\n原文</reply_suggestion>\n<reply_suggestion>继续</reply_suggestion>\\n"
        XCTAssertEqual(ReplySuggestions.strip(text), body)
        XCTAssertEqual(ReplySuggestions.of(text), ["保留\\n原文", "继续"])
        let unfinished = body + "\\n<reply_suggestion>未结束"
        XCTAssertEqual(ReplySuggestions.strip(unfinished), unfinished)
        XCTAssertEqual(ReplySuggestions.of(unfinished), [])
    }

    func testTagsInsideCodeOrQuotesAreNeverRemovedOrOffered() {
        let tag = "<reply_suggestion>示例</reply_suggestion>"
        let samples = [
            "这是示例\n\n```text\n\(tag)\n```",
            "这是未闭合的代码块\n\n```text\n\(tag)",
            "这是代码块\n\n~~~text\n例子\\n\\n\(tag)",
            "这是缩进代码\n\n    \(tag)",
            "这是引用\n\n> \(tag)",
            "这是引用\n\n> 例子\\n\\n\(tag)",
            "这是行内代码 `例子\\n\(tag)`",
            "> 引用\n\(tag)"
        ]
        for text in samples {
            XCTAssertEqual(ReplySuggestions.strip(text), text)
            XCTAssertEqual(ReplySuggestions.of(text), [], text)
        }
    }
}
