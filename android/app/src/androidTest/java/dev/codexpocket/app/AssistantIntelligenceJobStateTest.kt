package dev.codexpocket.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Pure state checks; no device navigation or model calls. */
@RunWith(AndroidJUnit4::class)
class AssistantIntelligenceJobStateTest {
    private val task = AssistantTask("head", "update", AssistantTaskStatus.Paused, null, false, null)
    private val operation = AssistantOperation("original-op", "Execution", "head", AssistantOperationPhase.Paused, false, null, null, null)
    private val events = listOf(
        AssistantEvent(112, "unknown", operation.id, "unknown", "Native start requires reconciliation (DirectoryAuthorization)", null),
        AssistantEvent(113, "paused", operation.id, "paused", "Proven not dispatched; explicit resume required", null))
    private val snapshot = AssistantSnapshot(fresh = true, tasks = listOf(task), operations = listOf(operation), events = events)

    @Test fun pausedUndispatchedExecutionIsDetectedWithoutCoordinatorRecoveryOffer() {
        assertNull(operation.handoffRecovery)
        assertEquals(operation, intelligenceUndispatchedExecution(snapshot, task))
        assertTrue(snapshot.events.first().detail.contains("DirectoryAuthorization"))
    }

    @Test fun reconciledOriginalOperationCanContinueWithoutChangingItsIdentity() {
        val runningTask = task.copy(status = AssistantTaskStatus.Running, activeRunId = operation.id)
        val running = operation.copy(phase = AssistantOperationPhase.Running, threadId = "original-thread")
        assertNull(intelligenceUndispatchedExecution(snapshot.copy(tasks = listOf(runningTask), operations = listOf(running)), runningTask))
        val completedTask = runningTask.copy(status = AssistantTaskStatus.Done)
        assertNull(intelligenceUndispatchedExecution(snapshot.copy(tasks = listOf(completedTask),
            operations = listOf(running.copy(phase = AssistantOperationPhase.Completed))), completedTask))
        assertEquals("original-op", running.id)
    }

    @Test fun unknownCachedAndActualStopAreNotMisreportedAsUndispatched() {
        assertNull(intelligenceUndispatchedExecution(snapshot.copy(fresh = false), task))
        assertNull(intelligenceUndispatchedExecution(snapshot, task.copy(reconciliationRequired = true)))
        assertNull(intelligenceUndispatchedExecution(snapshot.copy(operations = listOf(operation.copy(phase = AssistantOperationPhase.Unknown))), task))
        assertNull(intelligenceUndispatchedExecution(snapshot.copy(operations = listOf(operation.copy(threadId = "native-thread")),
            events = listOf(events.last().copy(detail = "Native execution stopped; explicit resume required"))), task))
        assertNull(intelligenceUndispatchedExecution(snapshot, task.copy(id = "another-head")))
    }

    private val marker = "IQA_BACKGROUND_run"
    private val report = "D:/codex2/.local/intelligence-qa-20261127/report.md"
    private fun syntaxTimeline(output: String = "SyntaxError: missing ) after argument list\r\n", exit: Int? = 1) =
        NativeTimeline(completedTurns = setOf("turn"), items = mapOf("command" to TimelineItem("turn", "command", "commandExecution",
            complete = true, raw = buildJsonObject {
                put("command", "node -e 'read $report; console.log($marker)'")
                put("aggregatedOutput", output); put("exitCode", exit?.let(::JsonPrimitive) ?: JsonNull)
            })))

    @Test fun syntaxFailureWithTerminalExitOneAndNoStartMarkerAllowsRepairPreflight() {
        val evidence = intelligenceBackgroundSyntaxFailure(syntaxTimeline(), marker, report)
        assertEquals("command", evidence.single().itemId)
        assertEquals(JsonPrimitive(1), evidence.single().raw["exitCode"])
    }

    @Test fun runningUnknownSuccessfulOrAlreadyStartedObservationCannotAuthorizeRepair() {
        listOf(syntaxTimeline().copy(activeTurn = "turn"), syntaxTimeline().copy(completedTurns = emptySet()),
            syntaxTimeline(exit = null), syntaxTimeline(exit = 0), syntaxTimeline(output = "File not found"),
            syntaxTimeline(output = "$marker\nSyntaxError: later failure")).forEach {
            assertTrue(runCatching { intelligenceBackgroundSyntaxFailure(it, marker, report) }.isFailure)
        }
    }

    @Test fun controlsRequireTheSameNativeCommandAndAnInterruptedTurn() {
        val item = TimelineItem("turn", "node", "commandExecution", complete = true, status = "interrupted",
            raw = buildJsonObject { put("exitCode", -1) })
        val stopped = NativeTimeline(items = mapOf(item.key to item), completedTurns = setOf("turn"),
            turns = mapOf("turn" to NativeTurnInfo("turn", status = "interrupted")))
        assertTrue(intelligenceControlsStopped(stopped, "turn", "node"))
        assertFalse(intelligenceControlsStopped(stopped, "turn", "other-command"))
        assertFalse(intelligenceControlsStopped(stopped.copy(activeTurn = "turn"), "turn", "node"))
        assertFalse(intelligenceControlsStopped(stopped.copy(turns = mapOf("turn" to NativeTurnInfo("turn", status = "completed"))), "turn", "node"))
        assertFalse(intelligenceControlsStopped(stopped.copy(turns = emptyMap()), "turn", "node"))
    }

    @Test fun onlyAcceptedIndependentStageEvidenceCanExtendAnOldUpdatesJobBaseline() {
        val later = buildJsonObject {
            put("job", buildJsonObject { put("jobId", "background-job") }); put("commandId", "background-command")
            put("sendAttempted", true); put("model", AssistantIntelligenceLiveDeviceTest.Model)
            put("priorJobs", JsonArray(listOf(JsonPrimitive("report-job")))); put("prompt", "read-only observation")
            put("conversationId", "chat")
        }
        assertTrue(intelligenceIndependentJobEvidence("update-command", later, "accepted", "read-only observation", "chat"))
        assertFalse(intelligenceIndependentJobEvidence("background-command", later, "accepted", "read-only observation", "chat"))
        assertFalse(intelligenceIndependentJobEvidence("update-command", later, "unknown", "read-only observation", "chat"))
        assertFalse(intelligenceIndependentJobEvidence("update-command", later, "accepted", "different prompt", "chat"))
        assertFalse(intelligenceIndependentJobEvidence("update-command", later, "accepted", "read-only observation", "other-chat"))
        assertFalse(intelligenceIndependentJobEvidence("update-command", JsonObject(later + ("priorJobs" to JsonArray(listOf(JsonPrimitive("background-job"))))),
            "accepted", "read-only observation", "chat"))
    }
}
