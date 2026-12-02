package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.assertEquals
import org.junit.Test

class OutgoingPositionTest {
    private val message = OutgoingUserMessage("local", ThreadKey("pc", "store", "thread"), "cmd", 2_000, "消息", "[]", "[]", 0, phase = "rejected")
    private val question = TimelineItem("first", "question", "agentMessage", raw = buildJsonObject {
        put("delivery", "async"); putJsonArray("questions") { addJsonObject { put("title", "在哪儿打开的？") } }
    })
    private val later = TimelineItem("second", "later", "userMessage", "后来的消息")
    private val history = NativeTimeline(items = listOf(question, later).associateBy { it.key })
    private fun keys(timeline: NativeTimeline, vararg messages: OutgoingUserMessage) =
        ConversationPresentation.rows(timeline.copy(outgoingMessages = messages.toList())).map { it.key }

    @Test fun oldFailedAnswerStaysWithItsQuestionEvenWithoutTurnTimes() {
        val reply = AsyncQuestions.reply(AsyncQuestions.pending(history).single(), "图像")
        assertEquals(listOf(question.key, message.displayKey, later.key), keys(history, message.copy(text = reply)))
    }

    @Test fun oldOrdinaryFailedSendPrecedesTurnsThatStartedAfterIt() {
        val timed = history.copy(turns = mapOf("second" to NativeTurnInfo("second", startedAtMs = 3_000)))
        assertEquals(listOf(question.key, message.displayKey, later.key), keys(timed, message))
    }

    @Test fun retryKeepsItsSlotBetweenItemsOfOneLiveTurnAndEchoReplacesItOnlyOnce() {
        val behind = later.copy(turnId = question.turnId)
        val sameTurn = history.copy(items = listOf(question, behind).associateBy { it.key })
        val retry = message.copy(commandId = "retry", phase = "preparing", afterItemKey = question.key)
        assertEquals(listOf(question.key, message.displayKey, behind.key), keys(sameTurn, retry))
        val echo = later.copy(itemId = "echo", raw = buildJsonObject { put("clientId", message.clientId) })
        assertEquals(listOf(question.key, behind.key, message.displayKey), keys(sameTurn.copy(items = sameTurn.items + (echo.key to echo)), retry))
        assertEquals(listOf(message.displayKey, question.key, behind.key), keys(sameTurn, message.copy(afterItemKey = "")))
    }
}
