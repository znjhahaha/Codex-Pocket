package dev.codexpocket.app.ui

import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class AssistantActivityTimelineTest {
    @Test fun standaloneBrowserCompletionIsNotAChatMessage() {
        val message = AssistantChatMessage("directive", "Assistant", "::browser-complete{title=\"Checked browser state\"}")
        assertTrue(assistantTimeline(AssistantUiState(AssistantSnapshot(), listOf(message))).isEmpty())
    }

    @Test fun directiveFilterPreservesNormalWordsAndCode() {
        val directive = "::browser-complete{title=\"Checked browser state\"}"
        assertEquals("前文\n\n后文", assistantDisplayText("前文\n$directive\n\n后文"))
        listOf("`$directive`", "示例：$directive", "    $directive", "> $directive", "```text\n$directive\n```", "~~~\n$directive\n~~~")
            .forEach { assertEquals(it, assistantDisplayText(it)) }
        val user = AssistantChatMessage("u", "User", directive)
        assertEquals(user, (assistantTimeline(AssistantUiState(AssistantSnapshot(), listOf(user))).single() as AssistantTimeline.Message).message)
    }

    private fun op(id: String, status: String = "completed", phase: AssistantOperationPhase = AssistantOperationPhase.Completed) =
        AssistantOperation(id, "Coordinator", null, phase, false, "thread", null, null, activity = listOf(
            AssistantActivity("tool", "browser", "查看 Chrome", status, 1_000, if (status == "running") null else 35_000,
                "若电脑上的 Codex 出现应用授权提示，请在电脑上处理。")))

    @Test fun eachProcessStaysNextToItsReplyIncludingUntimedHistory() {
        val state = AssistantUiState(AssistantSnapshot(operations = listOf(op("first"), op("second"))), listOf(
            AssistantChatMessage("a", "Assistant", "第一轮回复", operationId = "first"),
            AssistantChatMessage("u", "User", "下一件事"),
            AssistantChatMessage("b", "Assistant", "第二轮回复", operationId = "second")))
        assertEquals(listOf("message:a", "activity:first", "message:u", "message:b", "activity:second"), assistantTimeline(state).map { it.key })
        assertEquals(assistantTimeline(state), assistantStageRows(assistantTimeline(state), state.snapshot!!))
    }

    @Test fun noToolMeansNoProcessAndCompletedCoordinatorCannotHideToolFailure() {
        assertTrue(assistantTimeline(AssistantUiState(AssistantSnapshot(operations = listOf(op("plain").copy(activity = null))))).isEmpty())
        assertEquals("有一步没成功", assistantActivityView(op("o", "failed"), true, 99_000).label)
        assertEquals("没能完成", assistantActivityView(op("o", "failed", AssistantOperationPhase.Failed), true, 99_000).label)
        assertEquals("已中断", assistantActivityView(op("o", "interrupted"), true, 99_000).label)
        assertEquals("状态待确认", assistantActivityView(op("o", "unknown"), true, 99_000).label)
        assertEquals("状态待确认", assistantActivityView(op("o", "running"), true, 99_000).label)
        assertEquals("状态待确认", assistantActivityView(op("o", "running", AssistantOperationPhase.Running), false, 99_000).label)
        assertEquals("已中断", assistantActivityView(op("o", "running", AssistantOperationPhase.Paused), true, 99_000).label)
    }

    @Test fun elapsedUsesToolTimesAndBrowserHintIsConditional() {
        val done = assistantActivityView(op("o"), true, 999_000)
        assertEquals("已处理", done.label)
        assertEquals(34_000L, done.elapsedMs)
        val live = op("o", "running", AssistantOperationPhase.Running)
        assertNull(assistantActivityView(live, true, 5_000).hint)
        val long = assistantActivityView(live, true, 35_000)
        assertEquals("查看 Chrome", long.label)
        assertEquals(34_000L, long.elapsedMs)
        assertTrue(long.hint!!.startsWith("若"))
        assertEquals("34秒", assistantActivityDuration(done.elapsedMs!!))
        assertEquals("5分0秒", assistantActivityDuration(300_000))
    }

    @Test fun stoppingNeedsNativeConfirmationAndCompletedToolsCanStillBeFollowedByAReply() {
        val stopping = op("o", "running", AssistantOperationPhase.Running).copy(suspended = true)
        val pending = assistantActivityView(stopping, true, 35_000)
        assertEquals("正在停止 · 查看 Chrome", pending.label)
        assertEquals("running", pending.steps.single().status)
        assertEquals("已中断", assistantActivityView(stopping.copy(phase = AssistantOperationPhase.Paused), true, 35_000).label)
        val composing = assistantActivityView(op("o", phase = AssistantOperationPhase.Running), true, 35_000)
        assertEquals("已处理", composing.label)
        assertEquals("正在整理回复", composing.followUp)
        assertNull(assistantActivityView(op("o"), true, 35_000).followUp)
    }

    @Test fun coldRetainedRuntimeIsUnverifiedUntilRealActivityArrives() {
        val raw = pocketJson.parseToJsonElement("""{"runtimeId":"r","conversationId":"c","fresh":true,"runtimeReady":false,"snapshotSource":"retained",
            "operations":[{"id":"o","role":"Coordinator","phase":"Running","suspended":false,"conversationId":"c","mapping":{"thread_id":"t"},
            "activity":[{"id":"tool","kind":"browser","label":"查看 Chrome","status":"running","startedAtMs":1000}]}]}""").jsonObject
        val cold = AssistantUiState(AssistantSnapshot.from(raw))
        fun view(state: AssistantUiState): AssistantActivityView = state.activityOperations().single().let { (op, verified) -> assistantActivityView(op, verified, 35_000) }
        assertEquals("状态待确认", view(cold).label)
        assertFalse(view(cold).running)
        assertNull(view(cold).elapsedMs)
        val legacy = AssistantUiState(AssistantSnapshot.from(JsonObject(raw - "runtimeReady" - "snapshotSource")))
        assertTrue(view(legacy).running)
        val live = AssistantStream.reduce(cold, buildJsonObject {
            put("runtimeId", "r"); put("epoch", "e"); put("sequence", 1); put("kind", "coordinator_activity")
            put("operationId", "o"); put("conversationId", "c"); put("threadId", "t")
            put("activity", raw["operations"]!!.jsonArray.single().jsonObject["activity"]!!)
        })!!.state
        assertTrue(view(live).running)
        assertEquals("查看 Chrome", view(live).label)
        assertEquals(34_000L, view(live).elapsedMs)
    }
}
