package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

/** Some services open every step with an assistant message of one space. It is not something Codex said. */
class SilentReplyTest {
    private fun json(value: String) = pocketJson.parseToJsonElement(value).jsonObject
    private fun snapshot(items: String, status: String = "completed") = NativeReducer.snapshot(json("""
        {"status":{"type":"idle"},"turns":[{"id":"t","status":"$status","items":$items}]}
    """))
    private val blanks = """[
        {"id":"u","type":"userMessage","content":[{"type":"text","text":"继续"}]},
        {"id":"c1","type":"commandExecution","status":"completed","exitCode":0,"command":"a"},
        {"id":"msg_subfirst_1","type":"agentMessage","text":" "},
        {"id":"c2","type":"commandExecution","status":"completed","exitCode":0,"command":"b"},
        {"id":"msg_subfirst_2","type":"agentMessage","text":"\n"},
        {"id":"said","type":"agentMessage","text":"做完了。","phase":"final_answer"}]"""

    @Test fun aReplyOfNothingButSpaceIsNoRowAndDoesNotCutTheCommandsAroundItApart() {
        for (fold in listOf(true, false)) {
            val rows = ConversationPresentation.rows(snapshot(blanks, if (fold) "completed" else "interrupted"), foldTasks = fold)
            val shown = rows.flatMap { it.items }
            assertTrue(shown.none { it.itemId.startsWith("msg_subfirst") })
            assertEquals(listOf("u", "c1", "c2", "said"), shown.map { it.itemId })
            assertTrue(rows.none { it.kind in setOf(TranscriptKind.Answer, TranscriptKind.Commentary) && it.items.all { item -> item.text.isBlank() } })
        }
        // Unfolded, the two commands are one run of work again.
        val open = ConversationPresentation.rows(snapshot(blanks, "interrupted"), foldTasks = false)
        assertEquals(listOf("c1", "c2"), open.single { it.kind == TranscriptKind.Activity }.items.map { it.itemId })
    }

    @Test fun aReplyThatAsksOrShowsSomethingIsKeptEvenWithoutWords() {
        val asking = TimelineItem("t", "q", "agentMessage", "", raw = json("""{"type":"agentMessage","text":"","questions":[{"id":"1"}]}"""), complete = true)
        val picture = TimelineItem("t", "p", "agentMessage", " ", raw = json("""{"type":"agentMessage","text":" ","content":[{"type":"image","url":"x"}]}"""), complete = true)
        assertFalse(ConversationPresentation.silent(asking))
        assertFalse(ConversationPresentation.silent(picture))
        assertTrue(ConversationPresentation.silent(TimelineItem("t", "s", "agentMessage", " \n", complete = true)))
        assertFalse(ConversationPresentation.silent(TimelineItem("t", "u", "userMessage", " ", complete = true)))
    }
}
