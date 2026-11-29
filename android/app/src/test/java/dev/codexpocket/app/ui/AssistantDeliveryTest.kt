package dev.codexpocket.app.ui

import dev.codexpocket.app.data.*
import org.junit.Assert.*
import org.junit.Test

class AssistantDeliveryTest {
    private val task = AssistantTask("task", "整理项目报告", AssistantTaskStatus.Done, null, false, "完成说明")
    private val operation = AssistantOperation("run", "Execution", "task", AssistantOperationPhase.Completed, false, "native", null, "**报告**已完成")
    private val latest = AssistantChatMessage("latest", "User", "接着做另一件事", 300L)
    private fun rows(snapshot: AssistantSnapshot) = assistantStageRows(assistantTimeline(AssistantUiState(snapshot, listOf(latest))), snapshot)

    @Test fun completedTaskUsesJobCreationWhenItsActiveAttemptHasBeenCleared() {
        val snapshot = AssistantSnapshot(tasks = listOf(task), operations = listOf(operation),
            jobs = listOf(AssistantJob("task", "整理报告", "done", createdAtMs = 100L)))
        assertEquals(listOf("task:task", "message:latest"), rows(snapshot).map { it.key })
        assertEquals(100L, rows(snapshot).first().atMs)
        val refreshed = snapshot.copy(events = listOf(AssistantEvent(9, "late", "run", "completed", "回执晚到", 900L, taskId = "task")))
        assertEquals(rows(snapshot).map { it.key to it.atMs }, rows(refreshed).map { it.key to it.atMs })
    }

    @Test fun retainedAttemptTimeStillOrdersTaskAfterCompletion() {
        val snapshot = AssistantSnapshot(tasks = listOf(task), operations = listOf(operation),
            events = listOf(AssistantEvent(1, "started", "run", "started", "", 100L)))
        assertEquals(listOf("task:task", "message:latest"), rows(snapshot).map { it.key })
        assertEquals(100L, rows(snapshot).first().atMs)
    }

    @Test fun untimedHistoricalTaskNeverBecomesTheFooterAndKeepsItsUnknownStatus() {
        val uncertain = task.copy(status = AssistantTaskStatus.Unknown, reconciliationRequired = true)
        val snapshot = AssistantSnapshot(tasks = listOf(uncertain))
        val projected = rows(snapshot)
        assertEquals("message:latest", projected.last().key)
        val kept = projected.first() as AssistantTimeline.Task
        assertNull(kept.atMs)
        assertEquals(uncertain, kept.task)
    }

    @Test fun operationIdentityAnchorsDeliveryToItsReplyBeforeNewMessages() {
        val snapshot = AssistantSnapshot(tasks = listOf(task), operations = listOf(operation))
        val reply = AssistantChatMessage("reply", "Assistant", "已整理", 100L, operationId = "run")
        val timeline = assistantTimeline(AssistantUiState(snapshot, listOf(reply, latest)))
        assertEquals(listOf("message:reply", "task:task", "message:latest"), assistantStageRows(timeline, snapshot).map { it.key })
    }

    private fun artifact(id: String, version: String = "v1", content: String? = null) = AssistantArtifact(id, "task", "run", id,
        if (content == null) "file" else "text", content, null, version, 200L, "available")

    @Test fun generatedResultStaysInConversationAndEveryFileVersionRemainsAvailable() {
        val summary = artifact("result:run", content = operation.result + "\n")
        val first = artifact("report", "v1")
        val next = artifact("report", "v2")
        val snapshot = AssistantSnapshot(tasks = listOf(task), operations = listOf(operation), artifacts = listOf(summary, first, next, next))
        val items = assistantDeliveryItems(snapshot, "task")
        assertEquals(listOf("report@v1", "report@v2"), items.map { it.key })
        assertEquals(next, items.last().artifact)
    }

    @Test fun authoredTextIsKeptButExecutionResultNeverCreatesAnExtraPage() {
        val snapshot = AssistantSnapshot(tasks = listOf(task.copy(detail = operation.result)), operations = listOf(operation),
            artifacts = listOf(artifact("report", content = operation.result)))
        val items = assistantDeliveryItems(snapshot, "task")
        assertEquals(1, items.size)
        assertEquals("report", items.single().artifact.id)
    }

    @Test fun repeatedWorkConversationKeepsActiveAttemptAndItsHistoricalFiles() {
        val running = task.copy(id = "active", status = AssistantTaskStatus.Running)
        val newest = task.copy(id = "newest")
        val snapshot = AssistantSnapshot(tasks = listOf(task, running, newest), operations = listOf(operation,
            operation.copy(id = "active-op", taskId = "active", phase = AssistantOperationPhase.Running),
            operation.copy(id = "newest-op", taskId = "newest")),
            artifacts = listOf(artifact("old-file"), artifact("new-file").copy(taskId = "newest")))
        assertEquals(listOf("active"), assistantWorkTasks(snapshot).map { it.id })
        assertEquals(listOf("old-file", "new-file"), assistantDeliveryItems(snapshot, "active").map { it.artifact.id })
    }

    @Test fun matchingTitlesNeverCollapseDifferentNativeConversations() {
        val second = task.copy(id = "second")
        val snapshot = AssistantSnapshot(tasks = listOf(task, second), operations = listOf(operation,
            operation.copy(id = "other-op", taskId = "second", threadId = "different")))
        assertEquals(listOf("task", "second"), assistantWorkTasks(snapshot).map { it.id })
    }

    @Test fun retainedContinuationKeepsOriginalBranchActionsAndTitle() {
        val continuation = task.copy(id = "continuation")
        val root = AssistantJob("task", "工作标题", "done", threadId = "native", workspaceMode = "worktree", branch = "assistant/test", readyToMerge = true)
        val snapshot = AssistantSnapshot(tasks = listOf(task, continuation), jobs = listOf(root), operations = listOf(operation,
            operation.copy(id = "continued-op", taskId = "continuation")))
        val shown = assistantWorkTasks(snapshot).single()
        assertEquals("continuation", shown.id)
        val view = AssistantUiState(snapshot).jobView(shown)
        assertEquals(root, view.job)
        assertEquals("工作标题", view.title)
        assertEquals("task", view.job?.taskId)
    }

    @Test fun pendingAndUnknownRequestsRemainIndividuallyAddressable() {
        val unknown = task.copy(id = "unknown", status = AssistantTaskStatus.Unknown, reconciliationRequired = true)
        val pending = task.copy(id = "pending", status = AssistantTaskStatus.WaitingUser)
        val snapshot = AssistantSnapshot(tasks = listOf(task, unknown, pending), operations = listOf(operation,
            operation.copy(id = "unknown-op", taskId = "unknown"), operation.copy(id = "pending-op", taskId = "pending")))
        assertEquals(listOf("task", "unknown", "pending"), assistantWorkTasks(snapshot).map { it.id })
    }
}
