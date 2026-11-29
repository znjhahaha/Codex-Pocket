package dev.codexpocket.app

import androidx.compose.ui.test.*
import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.Assert.*

/** A native terminal is history. Only a live question accepts Answer; recovery explicitly ends
 * the pending handle, verifies resolution, then sends one separately journaled user follow-up. */
internal fun AssistantIntelligenceLiveDeviceTest.runFormatQuestion() {
    val original = sendOnce("我稍后要委派一个项目概览报告任务。现在先用一个可以在界面直接回答的问题，向我确认最终报告格式（Markdown 或纯文本）。在得到回答之前不要执行；得到回答后只确认我的格式选择并等待下一条指令。本轮不读写项目文件、不创建执行任务。")
    var selected: AssistantOperation? = null
    await("The original request must expose a live or retained format question", 90_000) {
        assertNoFormatTask()
        val saved = record["questionOperationId"]?.jsonPrimitive?.content
        val candidates = snapshot.operations.filter { it.role == "Coordinator" && it.id !in strings("priorOperations") }
        selected = if (saved != null) candidates.singleOrNull { it.id == saved }
            else candidates.singleOrNull { it.question?.kind == AssistantQuestionKind.Input || it.heldInputs.isNotEmpty() }
        if (selected == null && candidates.isNotEmpty() && candidates.all { it.phase in QuestionTerminal }) {
            observe(); save()
            error("Original request ended without an answerable or retained input; no resend")
        }
        selected != null
    }
    val operationId = checkNotNull(selected).id
    record["questionOperationId"] = JsonPrimitive(operationId); observe(); save()
    if (record["answerAttempted"] == JsonPrimitive(true) && record["answerPath"] != JsonPrimitive("recovery_followup")) {
        finishLiveAnswer(original, operationId)
        return
    }
    if (selected!!.phase == AssistantOperationPhase.Waiting) {
        try {
            answerLiveFormat(operationId)
            finishLiveAnswer(original, operationId)
            return
        } catch (_: FormatQuestionEnded) {
            // It ended while we were navigating, before any answer click. Preserve that fact.
            observe(); save()
        }
    }
    recoverFormatThenContinue(operationId)
}

private val QuestionTerminal = setOf(AssistantOperationPhase.Completed, AssistantOperationPhase.Failed, AssistantOperationPhase.Paused)
private class FormatQuestionEnded : RuntimeException()
private fun AssistantIntelligenceLiveDeviceTest.assertNoFormatTask() {
    assertTrue("Format confirmation must not start execution tasks", snapshot.tasks.all { it.id in strings("priorTasks") })
}
private fun AssistantIntelligenceLiveDeviceTest.questionOperation(id: String) =
    checkNotNull(snapshot.operations.singleOrNull { it.id == id }) { "Original format operation disappeared; do not resend" }

private fun AssistantIntelligenceLiveDeviceTest.openAttention(checkState: () -> Unit) {
    if (!ui.exists("assistant-attention-sheet")) {
        ui.await("The current question must reach its attention capsule", 15_000) {
            checkState()
            ui.nodeEnabled("assistant-attention")
        }
        ui.frames(2); checkState()
        ui.checkpoint("open original question through attention capsule")
        compose.onNodeWithTag("assistant-attention").assertIsDisplayed().performClick()
        ui.await("The existing attention sheet must open", 15_000) {
            checkState(); ui.exists("assistant-attention-sheet")
        }
        ui.frames(20)
    }
    checkState()
}
private fun AssistantIntelligenceLiveDeviceTest.closeAttention() {
    if (ui.exists("assistant-attention-sheet")) {
        compose.onNodeWithContentDescription("关闭").performClick(); ui.frames(20)
        ui.await("The question sheet must close") { !ui.exists("assistant-attention-sheet") }
    }
}

private fun AssistantIntelligenceLiveDeviceTest.answerLiveFormat(id: String) {
    val question = checkNotNull(questionOperation(id).question)
    fun current() {
        assertNoFormatTask()
        val op = questionOperation(id)
        if (op.phase in QuestionTerminal) throw FormatQuestionEnded()
        check(op.phase == AssistantOperationPhase.Waiting && op.question?.requestId == question.requestId && !op.suspended) {
            "The original question changed or is no longer answerable"
        }
    }
    current(); openAttention(::current)
    fun reveal(tag: String) = ui.reveal("assistant-attention-sheet",
        hasTestTag(tag) and hasAnyAncestor(hasTestTag("assistant-attention-sheet")), checkState = ::current)
    capture("format-question")
    val questions = runCatching { pocketJson.parseToJsonElement(question.text) as? JsonArray }.getOrNull()
    val submitTag = if (questions == null) {
        reveal("assistant-answer:$id").performTextReplacement("Markdown"); ui.frames(2)
        "assistant-respond:$id"
    } else {
        val batch = QuestionBatches.blocking("assistant:${snapshot.runtimeId}:$id:${question.requestId}", buildJsonObject { put("questions", questions) })
        assertTrue("Only a valid non-secret format question may be answered", batch.valid && batch.questions.none { it.secret })
        assertEquals("Only report format is authorized", 1, batch.questions.size)
        val q = batch.questions.single()
        val option = q.options.indexOfFirst { it.label.contains("markdown", true) }
        if (option >= 0) reveal("question-option:${q.id}:$option").assertIsEnabled().performClick()
        else {
            assertTrue("The question must accept Markdown", q.allowsOther)
            if (q.options.isNotEmpty()) reveal("question-other:${q.id}").performClick()
            reveal("question-answer:${q.id}").performTextReplacement("Markdown")
        }
        ui.frames(2); "question-submit"
    }
    val submit = reveal(submitTag)
    await("The original answer must be enabled and fresh", 30_000) {
        current()
        snapshot.fresh == true && repository.state.value.assistant.readError == null &&
            runCatching { submit.assertIsEnabled() }.isSuccess
    }
    current()
    record["questionRequestId"] = JsonPrimitive(question.requestId)
    record["answer"] = JsonPrimitive("Markdown"); record["answerPath"] = JsonPrimitive("live_input")
    record["answerPriorReplies"] = JsonArray(repository.state.value.assistant.messages.map { JsonPrimitive(it.id) })
    record["answerAttempted"] = JsonPrimitive(true); save()
    ui.checkpoint("submit original live format answer")
    submit.assertIsEnabled().performClick()
}

private fun AssistantIntelligenceLiveDeviceTest.finishLiveAnswer(commandId: String, id: String) {
    await("The original format answer must be confirmed", 120_000) {
        assertNoFormatTask()
        val op = questionOperation(id)
        val submitted = op.heldInputs.any { it.requestId == record["questionRequestId"]?.jsonPrimitive?.content && it.answer == AssistantInputAnswer.Submitted }
        val response = snapshot.events.any { it.operationId == id && it.kind == "human_response" }
        val uncertain = op.heldInputs.any { it.answer == AssistantInputAnswer.Unknown } ||
            repository.state.value.assistant.pendingActions.any { it.startsWith("assistant/respond") } ||
            "assistant/respond" in repository.state.value.assistant.unconfirmedActions
        if (snapshot.fresh == true && op.phase in QuestionTerminal && !submitted && !response && !uncertain) {
            observe(); save(); error("Native turn ended without confirming the submitted answer; do not report success or resend")
        }
        submitted || response
    }
    val evidence = linkedMapOf(
        "priorOperations" to record.getValue("priorOperations"),
        "priorTasks" to record.getValue("priorTasks"),
        "priorReplies" to record.getValue("answerPriorReplies"),
    )
    val reply = completedReply(commandId, entry = evidence, evidenceKey = "answeredReply")
    assertTrue("A reply after the real answer must acknowledge Markdown", reply.contains("Markdown", true))
    record["answerConfirmed"] = JsonPrimitive(true); save(); closeAttention()
}

private fun AssistantIntelligenceLiveDeviceTest.recoverFormatThenContinue(id: String) {
    val op = questionOperation(id)
    assertTrue("Only an actual terminal input may enter recovery", op.phase in QuestionTerminal)
    val inputs = op.heldInputs
    assertEquals("Only the one retained format question is authorized", 1, inputs.size)
    val held = inputs.single()
    record["questionRequestId"] = JsonPrimitive(held.requestId)
    record["heldCallId"] = JsonPrimitive(held.callId)
    record["nativeTerminal"] = JsonPrimitive(held.terminal.name)
    record["answerPath"] = JsonPrimitive("recovery_followup"); observe(); save()
    assertTrue("The retained question must be the requested format choice", held.text.contains("Markdown", true))
    assertEquals("Do not replace an already submitted or uncertain answer", AssistantInputAnswer.NotSubmitted, held.answer)
    if (held.resolution != AssistantInputResolution.Resolved && record["recoveryAttempted"] != JsonPrimitive(true)) {
        var recovery: AssistantRecoveryRequest? = null
        await("Read a real recovery handle or fresh confirmation that it has resolved", 60_000) {
            assertNoFormatTask()
            recovery = snapshot.recoveries.singleOrNull { it.operationId == id }
            snapshot.fresh == true && (recovery != null || questionOperation(id).heldInputs.single { it.callId == held.callId }.resolution == AssistantInputResolution.Resolved)
        }
        recovery?.let { handle ->
            val tag = "assistant-recovery-end:$id:${handle.requestId}"
            fun originalStillPending() {
                assertNoFormatTask()
                check(snapshot.recoveries.any { it == handle }) { "Native recovery handle disappeared; resume read-only to verify resolution" }
            }
            openAttention(::originalStillPending)
            val end = ui.reveal("assistant-attention-sheet", hasTestTag(tag) and hasAnyAncestor(hasTestTag("assistant-attention-sheet")), checkState = ::originalStillPending)
            await("Only the original recovery handle may be ended", 30_000) {
                originalStillPending()
                snapshot.fresh == true && repository.state.value.assistant.readError == null && runCatching { end.assertIsEnabled() }.isSuccess
            }
            capture("original-recovery")
            record["recoveryRequestId"] = JsonPrimitive(handle.requestId) // Pending handle, never held question.requestId.
            record["recoveryCommandId"] = JsonPrimitive(AssistantActions.approve(snapshot.runtimeId.orEmpty(), id, handle.requestId, false).commandId)
            record["recoveryAttempted"] = JsonPrimitive(true); save()
            ui.checkpoint("explicitly end original pending request")
            end.assertIsEnabled().performClick()
        }
    }
    await("Native terminal and pending request must resolve before any follow-up", 90_000) {
        assertNoFormatTask()
        val command = record["recoveryCommandId"]?.jsonPrimitive?.content
        val receipt = repository.state.value.commands.firstOrNull { it.id == command }
        receipt?.let {
            assertNotEquals("Ending the original request was rejected", "rejected", it.status)
        }
        val current = questionOperation(id).heldInputs.single { it.callId == held.callId }
        snapshot.fresh == true && repository.state.value.assistant.readError == null &&
            current.resolution == AssistantInputResolution.Resolved && current.answer == AssistantInputAnswer.NotSubmitted &&
            snapshot.recoveries.none { it.operationId == id } &&
            repository.state.value.assistant.pendingActions.none { it.startsWith("assistant/respond") } &&
            "assistant/respond" !in repository.state.value.assistant.unconfirmedActions &&
            (receipt == null || !CommandPolicy.blocksNewSend(receipt.status))
    }
    record["originalResolved"] = JsonPrimitive(true); save(); closeAttention()
    val followup = LinkedHashMap((record["formatFollowup"] as? JsonObject).orEmpty())
    val command = sendOnce("Markdown。刚才已结束的格式问题，我选择 Markdown。请只确认这一选择并等待下一条指令，不创建任务、不读写项目文件。", followup, "formatFollowup")
    record["answer"] = JsonPrimitive("Markdown"); record["answerAttempted"] = JsonPrimitive(true); save()
    val reply = completedReply(command, entry = followup, evidenceKey = "formatFollowup")
    assertTrue("The explicit follow-up must really confirm Markdown", reply.contains("Markdown", true))
    record["answerConfirmed"] = JsonPrimitive(true); save()
}
