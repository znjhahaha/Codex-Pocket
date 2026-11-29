package dev.codexpocket.app

import dev.codexpocket.app.data.ReplySuggestions
import org.junit.Assert.assertEquals
import org.junit.Test

class ReplySuggestionsTest {
    @Test fun trailingSuggestionsAreSplitFromTheReply() {
        val text = "codex2 现在就一个在跑。\n\n<reply_suggestion>跑完了告诉我</reply_suggestion>\n<reply_suggestion>它查出啥了</reply_suggestion>"
        assertEquals("codex2 现在就一个在跑。", ReplySuggestions.strip(text))
        assertEquals(listOf("跑完了告诉我", "它查出啥了"), ReplySuggestions.of(text))
    }

    @Test fun listMarkersAndMultilineTagsAreTolerated() {
        val text = "好的\n- <reply_suggestion>先跑测试</reply_suggestion>\n2) <reply_suggestion>换个方向</reply_suggestion>"
        assertEquals(listOf("先跑测试", "换个方向"), ReplySuggestions.of(text))
        assertEquals("好的", ReplySuggestions.strip(text))
    }

    @Test fun aSuggestionStillStreamingIsHiddenButNotOffered() {
        for (tail in listOf("<", "<reply_sugg", "<reply_suggestion>跑完", "<reply_suggestion>跑完</reply_sug")) {
            val text = "说完了\n<reply_suggestion>好</reply_suggestion>\n$tail"
            assertEquals(tail, "说完了", ReplySuggestions.strip(text))
            assertEquals(tail, listOf("好"), ReplySuggestions.of(text))
        }
    }

    @Test fun tagsInTheMiddleOrAloneStayText() {
        val quoted = "写成 <reply_suggestion>x</reply_suggestion> 这样\n然后继续说明"
        assertEquals(quoted, ReplySuggestions.strip(quoted))
        assertEquals(emptyList<String>(), ReplySuggestions.of(quoted))
        val alone = "<reply_suggestion>只有建议</reply_suggestion>"
        assertEquals(alone, ReplySuggestions.strip(alone))
        assertEquals("普通回复", ReplySuggestions.strip("普通回复"))
    }

    @Test fun atMostFourShortOnesAreOffered() {
        val text = "回复\n" + (1..6).joinToString("\n") { "<reply_suggestion>选项$it</reply_suggestion>" } +
            "\n<reply_suggestion>${"长".repeat(81)}</reply_suggestion>"
        assertEquals(listOf("选项1", "选项2", "选项3", "选项4"), ReplySuggestions.of(text))
    }

    @Test fun lunaRc64LiteralNewlineSuffixOffersChipsWithoutDecodingTheReply() {
        val original = checkNotNull(javaClass.getResource("/assistant/luna-rc64-query.txt")).readText()
        val suffix = original.indexOf("\\n\\n<reply_suggestion>")
        check(suffix >= 0)
        assertEquals(listOf("打开一个会话", "再查未加载会话", "查看其他项目状态"), ReplySuggestions.of(original))
        assertEquals(original.substring(0, suffix), ReplySuggestions.strip(original))
    }

    @Test fun onlyTheCompleteStructuredSuffixAcceptsEscapedSeparators() {
        val body = "路径 `D:\\new\\notes` 和字面量 \\n 保持原样。\n\n```text\nline\\nnext\n```\n正文结束。"
        val text = body + "\\n\\n<reply_suggestion>保留\\n原文</reply_suggestion>\n<reply_suggestion>继续</reply_suggestion>\\n"
        assertEquals(body, ReplySuggestions.strip(text))
        assertEquals(listOf("保留\\n原文", "继续"), ReplySuggestions.of(text))
        val unfinished = body + "\\n<reply_suggestion>未结束"
        assertEquals(unfinished, ReplySuggestions.strip(unfinished))
        assertEquals(emptyList<String>(), ReplySuggestions.of(unfinished))
    }

    @Test fun tagsInsideCodeOrQuotesAreNeverRemovedOrOffered() {
        val tag = "<reply_suggestion>示例</reply_suggestion>"
        val samples = listOf(
            "这是示例\n\n```text\n$tag\n```",
            "这是未闭合的代码块\n\n```text\n$tag",
            "这是代码块\n\n~~~text\n例子\\n\\n$tag",
            "这是缩进代码\n\n    $tag",
            "这是引用\n\n> $tag",
            "这是引用\n\n> 例子\\n\\n$tag",
            "这是行内代码 `例子\\n$tag`"
        )
        samples.forEach { text ->
            assertEquals(text, text, ReplySuggestions.strip(text))
            assertEquals(text, emptyList<String>(), ReplySuggestions.of(text))
        }
    }
}
