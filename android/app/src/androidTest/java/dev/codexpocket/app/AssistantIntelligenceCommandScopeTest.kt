package dev.codexpocket.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Pure provenance regression; never launches an Activity, opens a connection or sends a model request. */
@RunWith(AndroidJUnit4::class)
class AssistantIntelligenceCommandScopeTest {
    private fun operation(id: String, phase: AssistantOperationPhase = AssistantOperationPhase.Completed) =
        AssistantOperation(id, "Coordinator", null, phase, false, "thread", null, null)

    private fun source(id: String, command: String? = null, managed: Set<String> = emptySet()): IntelligenceOperationSource {
        val prompt = "User handoffs: []\nManaged events: ${JsonObject(managed.associateWith { JsonPrimitive("job_settled: result") })}" +
            "\nActive jobs: [{\"taskId\":\"original-job\"}]\nRecent public conversation: []"
        return IntelligenceOperationSource.from(buildJsonObject {
            put("id", id); put("user_message_ids", JsonArray(listOfNotNull(command?.let { JsonPrimitive("user:$it") })))
            put("prompt", prompt)
        })
    }

    @Test fun oldDelegateIgnoresLaterFailedReviewAndPausedRetryButKeepsItsSettlement() {
        val operations = listOf(operation("delegate"), operation("settlement"),
            operation("review", AssistantOperationPhase.Failed), operation("retry", AssistantOperationPhase.Paused))
        val sources = listOf(source("delegate", "delegate-command"), source("settlement", managed = setOf("execution")),
            source("review", "review-command"), source("retry", "retry-command"))
        val scope = intelligenceCommandScope("delegate-command", operations, sources, setOf("execution"))
        scope.requireNoFailure()
        assertEquals(setOf("delegate", "settlement"), scope.operations.map { it.id }.toSet())
        assertTrue(scope.completed)
        assertEquals(AssistantOperationPhase.Failed, operations.single { it.id == "review" }.phase)
    }

    @Test fun thisCommandOrItsSettlementFailureStillFails() {
        for (failed in listOf("delegate", "settlement")) {
            val operations = listOf("delegate", "settlement").map {
                operation(it, if (it == failed) AssistantOperationPhase.Failed else AssistantOperationPhase.Completed)
            }
            val scope = intelligenceCommandScope("command", operations,
                listOf(source("delegate", "command"), source("settlement", managed = setOf("execution"))), setOf("execution"))
            assertTrue(runCatching { scope.requireNoFailure() }.exceptionOrNull() is IllegalStateException)
            assertFalse(scope.completed)
        }
        val held = operation("mine", AssistantOperationPhase.Paused).copy(
            handoffRecovery = AssistantHandoffRecovery("generation", listOf("user:command")))
        val recovery = intelligenceCommandScope("command", listOf(held), listOf(source("mine", "command")), emptySet())
        assertTrue(runCatching { recovery.requireNoFailure() }.exceptionOrNull() is IllegalStateException)
        assertFalse(recovery.completed)
    }

    @Test fun unrelatedCompletionCannotSatisfyUnknownOrMissingCommandEvidence() {
        val operations = listOf(operation("mine", AssistantOperationPhase.Unknown), operation("other"))
        val sources = listOf(source("mine", "command"), source("other", "other-command", setOf("other-execution")))
        val scope = intelligenceCommandScope("command", operations, sources, setOf("execution"))
        scope.requireNoFailure()
        assertEquals(listOf("mine"), scope.operations.map { it.id })
        assertFalse(scope.completed)
        assertFalse(intelligenceCommandScope("missing-command", operations, sources, emptySet()).completed)
        assertFalse(intelligenceCommandScope("command", operations, sources.take(1), emptySet()).completed)
    }

    private fun neverDispatched(id: String) = operation(id, AssistantOperationPhase.Paused).copy(threadId = null,
        handoffRecovery = AssistantHandoffRecovery("generation", listOf("user:command")))
    private fun event(sequence: Long, operation: String, kind: String) = AssistantEvent(sequence, "event:$sequence", operation, kind, "", sequence)

    @Test fun explicitRecoveryChainUsesOnlyFinalAttemptWithoutRewritingHistory() {
        val operations = listOf(neverDispatched("original"), neverDispatched("first-recovery"), operation("final"))
        val events = listOf(event(102, "original", "unknown"), event(103, "original", "paused"),
            event(104, "original", "recovery_queued"), event(105, "first-recovery", "unknown"), event(106, "first-recovery", "paused"),
            event(107, "first-recovery", "recovery_queued"), event(108, "final", "running"), event(109, "final", "completed"))
        val scope = intelligenceCommandScope("command", operations, operations.map { source(it.id, "command") }, emptySet(), events)
        scope.requireNoFailure()
        assertTrue(scope.completed)
        assertEquals(listOf("final"), scope.effectiveOperations.map { it.id })
        assertEquals(setOf("original" to "first-recovery", "first-recovery" to "final"), scope.recoveryLinks.map { it.originalId to it.successorId }.toSet())
        assertEquals(operations, scope.operations)
        assertEquals(listOf(AssistantOperationPhase.Paused, AssistantOperationPhase.Paused), scope.operations.take(2).map { it.phase })
        assertEquals("unknown", events.first().kind)
    }

    @Test fun sameCommandCompletionWithoutOrderedRecoveryCannotSupersedePausedAttempt() {
        val operations = listOf(neverDispatched("original"), operation("later"))
        val sources = operations.map { source(it.id, "command") }
        for (events in listOf(emptyList(), listOf(event(2, "original", "recovery_queued")),
            listOf(event(1, "later", "completed"), event(2, "original", "recovery_queued")))) {
            val scope = intelligenceCommandScope("command", operations, sources, emptySet(), events)
            assertTrue(scope.recoveryLinks.isEmpty())
            assertFalse(scope.completed)
            assertTrue(runCatching { scope.requireNoFailure() }.exceptionOrNull() is IllegalStateException)
        }
        val onlyQueued = intelligenceCommandScope("command", operations.take(1), sources.take(1), emptySet(),
            listOf(event(2, "original", "recovery_queued")))
        assertFalse(onlyQueued.completed)
    }

    @Test fun recoveryNeverHidesFailedOrUnknownAttemptsOrAnUnrecoveredSuccessor() {
        val events = listOf(event(1, "original", "unknown"), event(2, "original", "recovery_queued"), event(3, "later", "running"))
        val sources = listOf(source("original", "command"), source("later", "command"))
        for (phase in listOf(AssistantOperationPhase.Failed, AssistantOperationPhase.Unknown)) {
            val original = operation("original", phase).copy(threadId = null)
            val scope = intelligenceCommandScope("command", listOf(original, operation("later")), sources, emptySet(), events)
            assertTrue(scope.recoveryLinks.isEmpty())
            assertFalse(scope.completed)
            assertEquals(phase, scope.operations.first().phase)
            if (phase == AssistantOperationPhase.Failed)
                assertTrue(runCatching { scope.requireNoFailure() }.exceptionOrNull() is IllegalStateException)
        }
        for (successor in listOf(neverDispatched("later"), operation("later", AssistantOperationPhase.Failed), operation("later", AssistantOperationPhase.Unknown))) {
            val scope = intelligenceCommandScope("command", listOf(neverDispatched("original"), successor), sources, emptySet(), events)
            assertEquals(listOf("later"), scope.effectiveOperations.map { it.id })
            assertFalse(scope.completed)
            if (successor.phase != AssistantOperationPhase.Unknown)
                assertTrue(runCatching { scope.requireNoFailure() }.exceptionOrNull() is IllegalStateException)
        }
    }
}
