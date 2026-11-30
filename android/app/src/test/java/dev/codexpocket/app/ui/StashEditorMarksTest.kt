package dev.codexpocket.app.ui

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import dev.codexpocket.app.data.*
import org.junit.Assert.*
import org.junit.Test

class StashEditorMarksTest {
    @Test fun theCharactersThatSayToDoOrListAreFoundWhereTheyStand() {
        val text = "标题\n- [ ] 买牛奶\n  * [x] 取快递\n- [ ]\n- 列表\n```\n- [ ] 代码\n```\n---"
        val marks = stashMarks(text)
        assertEquals(listOf("- [ ] ", "* [x] ", "- [ ]", "- "), marks.map { text.substring(it.start, it.end) })
        assertEquals(listOf(true, true, true, false), marks.map { it.task })
        assertEquals(listOf(false, true, false, false), marks.map { it.done })
        assertEquals(listOf(1, 2, 3, 4), marks.map { it.line })
        assertEquals("The indent is before the mark, not part of it", 2, marks[1].start - marks[1].lineStart)
    }

    @Test fun aMarkIsDeletedWholeAndTheCaretNeverRestsInsideOne() {
        val before = TextFieldValue("想法\n- [ ] 买牛奶", TextRange(9))
        // Backspace just after the box takes the box: the line is plain words again.
        assertEquals(TextFieldValue("想法\n买牛奶", TextRange(3)), stashGuard(before, TextFieldValue("想法\n- [ ]买牛奶", TextRange(8))))
        // Deleting words is deleting words.
        val words = TextFieldValue("想法\n- [ ] 买牛", TextRange(11))
        assertSame(words, stashGuard(TextFieldValue("想法\n- [ ] 买牛奶", TextRange(12)), words))
        // A selection that takes the whole mark with it is left as it was made.
        val cut = TextFieldValue("想法\n", TextRange(3))
        assertSame(cut, stashGuard(TextFieldValue("想法\n- [ ] 买牛奶", TextRange(3, 12)), cut))
        // A tap inside the box puts the caret after it; moving left from there steps over it to the line above.
        assertEquals(TextRange(9), stashGuard(TextFieldValue("想法\n- [ ] 买牛奶", TextRange(12)), TextFieldValue("想法\n- [ ] 买牛奶", TextRange(5))).selection)
        assertEquals(TextRange(2), stashGuard(before, TextFieldValue("想法\n- [ ] 买牛奶", TextRange(8))).selection)
        // The dot of a list is one thing too.
        assertEquals(TextFieldValue("列表", TextRange(0)), stashGuard(TextFieldValue("- 列表", TextRange(2)), TextFieldValue("-列表", TextRange(1))))
        assertEquals(1, stashLineAt("一\n二\n三", 3))
    }

    @Test fun inTheEditorTheMarkIsKeptOutOfSightAndTheTextIsNeverChanged() {
        val source = "- [x] 完成 ⏰ 2026-12-01 09:00\n- [ ] 任务\n- 列表\n普通"
        val styled = StashMarkdownStyle(Color.Gray, Color.Blue, Color.LightGray, drawn = true).filter(AnnotatedString(source))
        assertEquals(source, styled.text.text)
        val hidden = styled.text.spanStyles.filter { it.item.color == Color.Transparent }.map { source.substring(it.start, it.end) }
        assertEquals(listOf("- [x] ", "- [ ] ", "- "), hidden)
        assertEquals(5, styled.offsetMapping.originalToTransformed(5))
    }

    @Test fun aNoteIsNamedToTheAssistantWithAHash() {
        assertEquals(2 to "登", assistantNoteQuery("看 #登"))
        assertEquals(0 to "", assistantNoteQuery("#"))
        assertNull(assistantNoteQuery("看 #登录 一下"))
        assertNull(assistantNoteQuery("a#b"))
        assertNull("A note already named is a token, not a query", assistantNoteQuery("[Stash #3]"))
    }

    @Test fun aMessageNeverBegunGoesOnByItselfOnlyWhileItIsWhatTheConversationWaitsOn() {
        val operation = AssistantOperation("op", "Coordinator", null, AssistantOperationPhase.Paused, false, null, null, null,
            handoffRecovery = AssistantHandoffRecovery("g", listOf("user:m1")))
        fun message(id: String, role: String, at: Long?) = AssistantTimeline.Message(AssistantChatMessage(id, role, "x", at))
        val now = 100_000_000L
        assertTrue(assistantHandoffResumesItself(operation, listOf(message("a", "Assistant", 1), message("user:m1", "User", now - 60_000)), now))
        assertFalse("Something was said after it", assistantHandoffResumesItself(operation, listOf(message("user:m1", "User", now - 60_000), message("a", "Assistant", now)), now))
        assertFalse("It is another message", assistantHandoffResumesItself(operation, listOf(message("user:m2", "User", now - 60_000)), now))
        assertFalse("It is old", assistantHandoffResumesItself(operation, listOf(message("user:m1", "User", now - AssistantHandoffSelfResumeMillis - 1)), now))
        assertFalse(assistantHandoffResumesItself(operation.copy(handoffRecovery = null), listOf(message("user:m1", "User", now)), now))
    }
}
