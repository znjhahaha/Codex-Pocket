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
}
