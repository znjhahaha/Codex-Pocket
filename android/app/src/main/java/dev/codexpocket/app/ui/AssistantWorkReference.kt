package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*

internal fun AssistantSnapshot.workThread(task: AssistantTask): String? = job(task.id)?.threadId
    ?: taskOperations(task).lastOrNull { it.threadId != null }?.threadId

/** Repeated attempts share a work conversation. Unresolved requests keep their own identity. */
internal fun assistantWorkTasks(snapshot: AssistantSnapshot): List<AssistantTask> {
    val ordered = snapshot.orderedTasks()
    return ordered.groupBy { task ->
        val thread = snapshot.workThread(task)
        if (thread == null || task.reconciliationRequired || task.status == AssistantTaskStatus.Unknown || snapshot.taskNeedsAttention(task) ||
            snapshot.taskRecord(task.id)?.state in setOf("needs_verification", "stop_requested")) "task:${task.id}"
        else "thread:$thread"
    }.values.map { same -> same.lastOrNull { it.status in setOf(AssistantTaskStatus.Running, AssistantTaskStatus.Queued) }
        ?: same.lastOrNull { snapshot.job(it.id)?.activeTaskId == it.id } ?: same.last() }
}

/** One entry opens the actual work conversation; secondary operations live in its menu. */
@Composable
internal fun AssistantWorkReference(task: AssistantTask, state: AssistantUiState, canAct: Boolean,
    act: (() -> AssistantAction) -> Unit, navigate: (String) -> Unit, open: (String, String) -> Unit,
    confirm: (AssistantJobConfirm) -> Unit, modifier: Modifier = Modifier, nested: Boolean = false, openable: Boolean = true) {
    val snapshot = state.snapshot ?: return
    val view = state.jobView(task)
    val runtime = snapshot.runtimeId.orEmpty()
    val anchor = rememberPAnchor()
    var menu by remember { mutableStateOf(false) }
    var brief by remember { mutableStateOf(false) }
    val files = assistantDeliveryItems(snapshot, task.id)
    fun read() {
        snapshot.taskRecord(task.id)?.takeIf { it.unread && canAct }?.let { record -> act { assistantSeen(runtime, task.id, record.activitySequence) } }
        view.threadId?.takeIf { runtime.isNotBlank() }?.let { open(runtime, it) } ?: navigate("Task:${task.id}")
    }
    Column(modifier.testTag("assistant-chat-task:${task.id}"), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        PSurface(Modifier.fillMaxWidth().padding(end = if (nested) 0.dp else 36.dp), PocketRadii.control, Pocket.colors.surface,
            border = BorderStroke(1.dp, Pocket.colors.line)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1f).then(if (openable) Modifier.pocketPressable(role = Role.Button, onClickLabel = tr("打开工作对话")) { read() } else Modifier)
                    .testTag("assistant-work-open:${task.id}").padding(start = 12.dp, end = 4.dp, top = 10.dp, bottom = 10.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    AssistantJobGlyph(view, Modifier.size(18.dp))
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        PText(view.title, Modifier.testTag("assistant-chat-task-title:${task.id}"), style = Pocket.type.label,
                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                        PText(listOfNotNull(view.project, view.label, "待合入".takeIf { view.job?.readyToMerge == true }).joinToString(" · "),
                            style = Pocket.type.caption, color = assistantToneInk(view.tone), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    if (view.unread) PBadge("新", tone = PTone.Accent)
                    if (openable) PIcon(PocketIcons.ChevronRight, null, Modifier.size(16.dp), Pocket.colors.inkFaint)
                }
                PIconButton(PocketIcons.MoreHoriz, "工作选项", { menu = true }, Modifier.pocketAnchor(anchor).testTag("assistant-work-more:${task.id}"))
            }
        }
        if (files.isNotEmpty()) PTextAction("${files.size} 个文件", { navigate("Delivery:${task.id}") },
            Modifier.testTag("assistant-work-files:${task.id}"), tint = Pocket.colors.inkMuted,
            leading = PocketIcons.Description)
        if (!nested) view.pending.forEach { key(it.id) { AssistantHumanQuestion(it, runtime, state, canAct, act) } }
    }
    if (menu) PMenu("工作选项", { menu = false }, anchor) {
        if (view.canStop) PRow("停止", { menu = false; confirm(AssistantJobConfirm(AssistantJobConfirmKind.Stop, task.id)) },
            Modifier.testTag("assistant-job-stop:${task.id}"), enabled = canAct && !state.busy("assistant/task/pause", task.id))
        if (task.status == AssistantTaskStatus.Paused && !view.unknown) PRow("继续", {
            menu = false; act { AssistantActions.task(runtime, task.id, true) }
        }, enabled = canAct && !state.busy("assistant/task/resume", task.id))
        if (task.status == AssistantTaskStatus.Failed && !view.unknown) PRow("重试", { menu = false; act { assistantRetry(runtime, task.id) } },
            enabled = canAct && !state.busy("assistant/v2/task/retry", task.id))
        if (view.job?.readyToMerge == true) PRow("合入改动", { menu = false; confirm(AssistantJobConfirm(AssistantJobConfirmKind.Merge, task.id)) },
            Modifier.testTag("assistant-job-merge:${task.id}"), enabled = canAct && !state.busy("assistant/v2/task/merge", view.job.taskId))
        if (view.job?.branchUndecided() == true && !view.canStop) PRow("丢弃分支", {
            menu = false; confirm(AssistantJobConfirm(AssistantJobConfirmKind.Discard, task.id))
        }, Modifier.testTag("assistant-job-discard:${task.id}"), enabled = canAct && !state.busy("assistant/v2/task/discard_worktree", view.job.taskId))
        PRow("工作说明", { menu = false; brief = true }, Modifier.testTag("assistant-work-brief:${task.id}"))
    }
    if (brief) PSheet("工作说明", { brief = false }) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            PText(task.prompt, style = Pocket.type.body)
            task.assignment?.completionCriteria?.takeIf(String::isNotBlank)?.let { PText(it, style = Pocket.type.bodySmall, color = Pocket.colors.inkMuted) }
            view.job?.diffStats?.let { PText(assistantDiffStats(it), Modifier.testTag("assistant-job-diff:${task.id}"), style = Pocket.type.labelSmall) }
            view.job?.let(::assistantMergeOutcome)?.let { (text, tone) -> PText(text, Modifier.testTag("assistant-job-merge-outcome:${task.id}"), style = Pocket.type.bodySmall, color = assistantToneInk(tone)) }
        }
    }
}
