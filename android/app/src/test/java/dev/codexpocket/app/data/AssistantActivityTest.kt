package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class AssistantActivityTest {
    private fun step(status: String = "running", id: String = "browser", label: String = "查看 Chrome") = buildJsonObject {
        put("id", id); put("kind", "browser"); put("label", label); put("status", status); put("startedAtMs", 1_000)
        if (status != "running") put("completedAtMs", 35_000)
        put("detail", "若电脑上的 Codex 出现应用授权提示，请在电脑上处理。")
    }
    private fun snapshot(activity: JsonElement? = null, phase: String = "Running") = AssistantSnapshot.from(buildJsonObject {
        put("runtimeId", "r"); put("conversationId", "c"); put("activeCoordinatorOperationId", "op"); put("fresh", true)
        putJsonArray("operations") { add(buildJsonObject {
            put("id", "op"); put("role", "Coordinator"); put("phase", phase); put("suspended", false); put("conversationId", "c")
            putJsonObject("mapping") { put("thread_id", "t") }; activity?.let { put("activity", it) }
        }) }
    })
    private fun frame(sequence: Long = 1, status: String = "running", conversation: String = "c", thread: String = "t", epoch: String = "e",
        items: JsonElement = JsonArray(listOf(step(status)))) = buildJsonObject {
        put("runtimeId", "r"); put("epoch", epoch); put("sequence", sequence); put("kind", "coordinator_activity")
        put("operationId", "op"); put("conversationId", conversation); put("threadId", thread); put("activity", items)
    }
    private fun AssistantUiState.apply(raw: JsonObject) = AssistantStream.reduce(this, raw)!!.state
    private fun AssistantUiState.steps() = activityOperations().single().first.activity!!

    @Test fun activityFramesRequireTheirOperationAndActivityArray() {
        val missing = buildJsonObject {
            put("runtimeId", "r"); put("epoch", "e"); put("sequence", 1)
            put("kind", "coordinator_activity"); put("conversationId", "c"); put("threadId", "t")
        }
        assertNull(AssistantStreamFrame.from(missing))
        assertNull(AssistantStreamFrame.from(JsonObject(missing + ("operationId" to JsonPrimitive("op")))))
    }

    @Test fun snapshotAndStreamUseTheSameBoundedContractWithoutPrivateOutput() {
        val raw = JsonArray(listOf(JsonObject(step() + ("output" to JsonPrimitive("PRIVATE_OUTPUT")))))
        val saved = snapshot(raw).operations.single().activity!!
        assertEquals(saved, AssistantStreamFrame.from(frame(items = raw))!!.activity)
        assertFalse(saved.toString().contains("PRIVATE_OUTPUT"))
        assertNull(snapshot().operations.single().activity)
        assertEquals(emptyList<AssistantActivity>(), snapshot(JsonArray(emptyList())).operations.single().activity)
        val oversized = JsonArray(List(65) { step(id = "step-$it") })
        assertNull(AssistantStreamFrame.from(frame(items = oversized)))
        assertNull(snapshot(oversized).operations.single().activity)
        assertEquals(64, AssistantStreamFrame.from(frame(items = JsonArray(List(64) { step(id = "step-$it") })))!!.activity!!.size)
    }

    @Test fun malformedActivityNeverConsumesSequence() {
        val state = AssistantUiState(snapshot()).apply(frame())
        val invalid = listOf(JsonPrimitive("x"), JsonArray(listOf(JsonPrimitive(1))), JsonArray(listOf(step(), step())),
            JsonArray(listOf(JsonObject(step() + ("status" to JsonPrimitive("Completed"))))),
            JsonArray(listOf(JsonObject(step() + ("startedAtMs" to JsonPrimitive("1"))))),
            JsonArray(listOf(JsonObject(step() + ("detail" to JsonPrimitive(false))))),
            JsonArray(listOf(JsonObject(step() + ("label" to JsonPrimitive(""))))))
        invalid.forEach { assertNull(AssistantStream.reduce(state, frame(2, items = it))) }
        assertEquals("failed", state.apply(frame(2, "failed")).steps().single().status)
    }

    @Test fun completeWindowsReplaceAndOldOrRepeatedFramesCannotResurrectWork() {
        val running = AssistantUiState(snapshot()).apply(frame())
        val failed = running.apply(frame(2, "failed"))
        assertEquals("failed", failed.apply(frame()).steps().single().status)
        assertEquals("failed", failed.apply(frame(2)).steps().single().status)
        assertEquals("failed", failed.apply(frame(3)).steps().single().status)
        val replacement = failed.apply(frame(4, items = JsonArray(listOf(step(id = "next")))))
        assertEquals(listOf("next"), replacement.steps().map { it.id })
    }

    @Test fun aLateCachedReadCannotReplaceTheNewerWindowOrAFailedTool() {
        val initial = AssistantUiState(snapshot()).apply(frame())
        val failed = initial.apply(frame(2, "failed"))
        val stale = failed.copy(snapshot = snapshot(JsonArray(listOf(step())))).streamReconciled("r", initial.streamRevision, initial.snapshot)
        assertEquals("failed", stale.steps().single().status)
        val stored = failed.copy(snapshot = snapshot(JsonArray(listOf(step("failed"))), "Completed"))
            .streamReconciled("r", failed.streamRevision, initial.snapshot)
        assertTrue(stored.liveCoordinatorActivity.isEmpty())
        assertEquals("failed", stored.apply(frame(3)).steps().single().status)
        val cached = stored.copy(snapshot = snapshot(JsonArray(listOf(step())))).streamReconciled("r", -1, stored.snapshot)
        assertEquals("failed", cached.steps().single().status)
    }

    @Test fun disconnectReentryAndRetiredEpochDoNotRestartATerminalTool() {
        val failed = AssistantUiState(snapshot()).apply(frame(1, "failed"))
        val offline = failed.withoutStream()
        assertFalse(offline.activityOperations().single().second)
        assertEquals("failed", offline.steps().single().status)
        val resumed = offline.apply(frame(1, "running", epoch = "new"))
        assertEquals("failed", resumed.steps().single().status)
        assertEquals(resumed, resumed.apply(frame(99, epoch = "e")))
        val different = resumed.copy(snapshot = snapshot().copy(runtimeId = "other")).streamReconciled("r", resumed.streamRevision)
        assertTrue(different.liveCoordinatorActivity.isEmpty())
    }

    @Test fun activityCannotLeakAcrossConversationThreadOrRuntime() {
        val initial = AssistantUiState(snapshot())
        assertTrue(initial.apply(frame(conversation = "other")).activityOperations().isEmpty())
        assertTrue(initial.apply(frame(thread = "other")).activityOperations().isEmpty())
        val active = initial.apply(frame())
        val switched = active.copy(snapshot = active.snapshot!!.copy(conversationId = "other", operations = emptyList()))
            .streamReconciled("r", active.streamRevision, active.snapshot)
        assertTrue(switched.activityOperations().isEmpty())
        assertNull(AssistantStream.reduce(active, JsonObject(frame(2) + ("runtimeId" to JsonPrimitive("other")))))
        val incoming = initial.copy(snapshot = initial.snapshot!!.copy(operations = emptyList())).apply(frame())
        assertEquals("op", incoming.activityOperations().single().first.id)
    }

    @Test fun activityNeverChangesDraftsOrReceipts() {
        val initial = AssistantUiState(snapshot(), pendingActions = setOf("assistant/send"), unconfirmedActions = setOf("assistant/respond"),
            messages = listOf(AssistantChatMessage("u", "User", "消息")), error = "发送尚未确认",
            sendReceipts = listOf(AssistantSendReceipt("once", "pc", "r", "c", "accepted")))
        val changed = initial.apply(frame()).withStreamUnverified()
        assertEquals(initial.messages, changed.messages)
        assertEquals(initial.pendingActions, changed.pendingActions)
        assertEquals(initial.unconfirmedActions, changed.unconfirmedActions)
        assertEquals(initial.sendReceipts, changed.sendReceipts)
        assertEquals(initial.error, changed.error)
    }

    @Test fun terminalSnapshotEnrichesTheSameResultWithoutReclassifyingFailureAsSuccess() {
        val preliminary = AssistantUiState(snapshot()).apply(frame(1, "failed", items = JsonArray(listOf(
            JsonObject(step("failed") - "completedAtMs" - "detail")))))
        val precise = JsonObject(step("failed") + mapOf("startedAtMs" to JsonPrimitive(500), "completedAtMs" to JsonPrimitive(300_500),
            "detail" to JsonPrimitive("电脑端应用授权等待超时，请在电脑上的 Codex 授权后再试。")))
        val saved = preliminary.copy(snapshot = snapshot(JsonArray(listOf(precise)), "Completed"))
            .streamReconciled("r", preliminary.streamRevision, preliminary.snapshot)
        val result = saved.steps().single()
        assertEquals("failed", result.status)
        assertEquals(500L, result.startedAtMs)
        assertEquals(300_500L, result.completedAtMs)
        assertTrue(result.detail!!.contains("等待超时"))
        val streamed = saved.apply(frame(2, items = JsonArray(listOf(JsonObject(precise + ("completedAtMs" to JsonPrimitive(302_000)))))))
        assertEquals(302_000L, streamed.steps().single().completedAtMs)
        val corrected = JsonObject(precise + ("completedAtMs" to JsonPrimitive(301_000)))
        val updated = saved.copy(snapshot = snapshot(JsonArray(listOf(corrected)), "Completed"))
            .streamReconciled("r", saved.streamRevision, saved.snapshot)
        assertEquals(301_000L, updated.steps().single().completedAtMs)
        val falseSuccess = updated.copy(snapshot = snapshot(JsonArray(listOf(step("completed"))), "Completed"))
            .streamReconciled("r", updated.streamRevision, updated.snapshot)
        assertEquals(result.copy(completedAtMs = 301_000), falseSuccess.steps().single())
    }
}
