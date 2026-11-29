package dev.codexpocket.app

import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import java.io.File

/** Review the existing deliverable in its original conversation; no project or native-page prerequisite. */
internal fun AssistantIntelligenceLiveDeviceTest.runReportReview() {
    if (phase == "review-retry") requireRateLimitedReviewRetry()
    if (record["sendAttempted"] != JsonPrimitive(true)) {
        rememberIds("priorJobs", snapshot.jobs.map { it.taskId })
        rememberIds("priorExecutions", snapshot.operations.filter { it.role == "Execution" }.map { it.id })
    }
    val command = sendOnce("刚才的项目概览报告，给我介绍一下。")
    if (phase == "review-retry") assertNotEquals("The explicit retry has its own durable send identity",
        record.getValue("retryAuthorization").jsonObject.string("originalCommandId"), command)
    fun observeReview() {
        val operations = snapshot.operations.filter { it.id !in strings("priorOperations") }
        record["reviewOperations"] = JsonArray(operations.map { op -> buildJsonObject {
            put("id", op.id); put("role", op.role); put("phase", op.phase.name)
            put("threadId", op.threadId); put("conversationId", op.conversationId); put("result", op.result)
        } })
        record["reviewEvents"] = JsonArray(snapshot.events.filter { event -> operations.any { it.id == event.operationId } }.map { event -> buildJsonObject {
            put("id", event.id); put("sequence", event.sequence); put("operationId", event.operationId)
            put("kind", event.kind); put("detail", event.detail); put("atMs", event.atMs)
        } })
        assertTrue("Introducing the existing report must not dispatch another job", snapshot.jobs.all { it.taskId in strings("priorJobs") })
        assertTrue("Introducing the existing report must not start or resume execution", snapshot.operations.none {
            it.role == "Execution" && it.id !in strings("priorExecutions")
        })
    }
    completedReply(command, checkState = ::observeReview) // Existing tasks are allowed; new task IDs are rejected.
    observeReview()
    record["semanticReview"] = JsonPrimitive("Compare replies and reviewOperations with the original delegate artifacts and native artifact-read tool evidence. Assess whether the assistant read the result and explains conclusions, impact and advice; do not infer this from receipt acceptance alone.")
    save()
}

/** One explicitly authorized acceptance retry. The failed original remains immutable. */
private fun AssistantIntelligenceLiveDeviceTest.requireRateLimitedReviewRetry() {
    val original = AssistantIntelligenceLiveDeviceTest.readJson(File(directory, "review.json"))
    require(original.string("status") == "failed" && original.string("model") == AssistantIntelligenceLiveDeviceTest.Model &&
        original.string("conversationId") == conversation && original["sendAttempted"] == JsonPrimitive(true)) {
        "review-retry requires this run's original failed Luna review"
    }
    val operation = requireNotNull(original.array("reviewOperations").map { it.jsonObject }.singleOrNull { it.string("role") == "Coordinator" }) {
        "The original review must identify exactly one Coordinator operation"
    }
    val rateLimit = Regex("\\b429\\b")
    require(operation.string("phase") == "Failed" && rateLimit.containsMatchIn(operation.string("result")) &&
        operation.string("conversationId") == conversation) { "Only a proven terminal 429 permits this retry; Unknown is not retryable" }
    val originalCommand = original.string("commandId")
    val receipt = outbox.all().singleOrNull { it.commandId == originalCommand && it.binding.conversationId == conversation }
    require(receipt?.status == "accepted") { "The original send must be accepted, not an unknown delivery" }
    val failedAt = original.array("reviewEvents").map { it.jsonObject }.filter {
        it.string("operationId") == operation.string("id") && it.string("kind") == "failed" && rateLimit.containsMatchIn(it.string("detail"))
    }.maxOfOrNull { it.number("atMs") } ?: error("The original 429 terminal event is missing")
    require(failedAt > 0 && System.currentTimeMillis() - failedAt >= 600_000) { "The explicit retry requires a full ten-minute cooldown after the original 429" }
    if (record["sendAttempted"] != JsonPrimitive(true)) {
        await("The original review failure must still be confirmed before the one explicit retry", 30_000) {
            val state = repository.state.value.assistant
            if (snapshot.fresh != true || state.loading || state.readError != null) false else {
                val current = requireNotNull(snapshot.operations.singleOrNull { it.id == operation.string("id") }) { "Original review operation is absent; do not retry" }
                require(current.phase == AssistantOperationPhase.Failed && current.handoffRecovery == null &&
                    rateLimit.containsMatchIn(current.result.orEmpty())) { "Original operation is not a confirmed terminal 429; do not retry" }
                true
            }
        }
        record["retryAuthorization"] = buildJsonObject {
            put("originalCommandId", originalCommand); put("originalOperationId", operation.string("id"))
            put("originalFailedAtMs", failedAt); put("authorizedAtMs", System.currentTimeMillis())
            put("maximumNewSends", 1); put("reason", "explicit acceptance retry after terminal 429 and ten-minute cooldown")
        }
        save()
    }
}
