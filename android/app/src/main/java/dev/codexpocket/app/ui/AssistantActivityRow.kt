package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*

internal data class AssistantActivityView(val steps: List<AssistantActivity>, val label: String, val running: Boolean,
    val elapsedMs: Long?, val hint: String?, val followUp: String?)

/** A coordinator finishing says nothing about the outcome of an unfinished tool. */
internal fun assistantActivityView(operation: AssistantOperation, verified: Boolean, nowMs: Long): AssistantActivityView {
    val steps = operation.activity.orEmpty().map { step ->
        if (step.status != "running") step else step.copy(status = when {
            operation.phase == AssistantOperationPhase.Failed -> "failed"
            operation.phase == AssistantOperationPhase.Paused -> "interrupted"
            !verified || operation.phase in setOf(AssistantOperationPhase.Unknown, AssistantOperationPhase.Completed) -> "unknown"
            else -> "running"
        })
    }
    val active = steps.lastOrNull { it.status == "running" }
    val label = when {
        active != null && operation.suspended -> "正在停止 · ${active.label}"
        active != null && operation.phase == AssistantOperationPhase.Waiting -> "等待确认 · ${active.label}"
        active != null -> active.label
        // A step that did not work is said, in the reader's words. Whether the assistant got the thing done is in
        // its reply; only a turn that itself failed is an alarm.
        steps.any { it.status == "failed" } -> when {
            operation.phase == AssistantOperationPhase.Failed -> "没能完成"
            steps.count { it.status == "failed" } == 1 -> "有一步没成功"
            else -> "有 ${steps.count { it.status == "failed" }} 步没成功"
        }
        steps.any { it.status == "interrupted" } -> "已中断"
        steps.any { it.status == "unknown" } -> "状态待确认"
        else -> "已处理"
    }
    val start = steps.mapNotNull { it.startedAtMs }.minOrNull()
    val end = if (active != null) nowMs else steps.takeIf { it.all { s -> s.terminal && s.completedAtMs != null } }
        ?.mapNotNull { it.completedAtMs }?.maxOrNull()
    val elapsed = if (start != null && end != null) (end - start).coerceAtLeast(0) else null
    val hint = active?.takeIf { it.kind == "browser" && it.startedAtMs != null && nowMs - it.startedAtMs >= 10_000 }
        ?.detail?.takeIf { it.isNotBlank() }
    val followUp = if (active != null || !verified) null else when {
        operation.phase == AssistantOperationPhase.Running && operation.suspended -> "正在停止"
        operation.phase == AssistantOperationPhase.Running -> "正在整理回复"
        operation.phase == AssistantOperationPhase.Waiting -> "等待确认"
        else -> null
    }
    return AssistantActivityView(steps, label, active != null, elapsed, hint, followUp)
}

internal fun assistantActivityDuration(ms: Long): String {
    val seconds = ms.coerceAtLeast(0) / 1000
    return when {
        seconds < 60 -> "${seconds}秒"
        seconds < 3600 -> "${seconds / 60}分${seconds % 60}秒"
        else -> "${seconds / 3600}小时${seconds % 3600 / 60}分"
    }
}

/** One disclosure in the conversation, with plain reading rows underneath it. */
@Composable
internal fun AssistantActivityRow(operation: AssistantOperation, verified: Boolean, scope: String,
    nowMs: () -> Long = System::currentTimeMillis) {
    var expanded by rememberSaveable(scope, operation.id) { mutableStateOf(false) }
    var clock by remember(operation.id) { mutableLongStateOf(nowMs()) }
    val currentClock = rememberUpdatedState(nowMs)
    val view = assistantActivityView(operation, verified, clock)
    LaunchedEffect(operation.id, view.running) {
        clock = currentClock.value()
        while (view.running) { pocketPause(1000); clock = currentClock.value() }
    }
    val c = Pocket.colors
    val ink = if (operation.phase == AssistantOperationPhase.Failed && view.steps.any { it.status == "failed" }) c.danger else c.inkMuted
    Column(Modifier.fillMaxWidth().testTag("assistant-activity:${operation.id}")) {
        Row(Modifier.fillMaxWidth().pocketMinTouch()
            .pocketPressable(role = Role.Button, pressedScale = .99f,
                onClickLabel = tr(if (expanded) "收起执行步骤" else "展开执行步骤")) { expanded = !expanded }
            .testTag("assistant-activity-toggle:${operation.id}")
            .semantics { stateDescription = tr(if (expanded) "已展开" else "已收起") }
            .padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            PText(view.label, Modifier.weight(1f, fill = false), style = Pocket.type.labelSmall, color = ink,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            view.elapsedMs?.let { PText("· ${assistantActivityDuration(it)}", style = Pocket.type.labelSmall, color = c.inkMuted, maxLines = 1) }
            PToggleGlyph(MotionGlyphs.Chevron, expanded, Modifier.size(15.dp), c.inkFaint)
        }
        view.followUp?.let { PText(it, Modifier.testTag("assistant-activity-followup:${operation.id}"), style = Pocket.type.caption, color = c.inkMuted) }
        PExpand(expanded) { Column(Modifier.padding(start = 4.dp, top = 2.dp, bottom = 6.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            view.steps.forEach { step -> key(step.id) {
                Column(Modifier.fillMaxWidth().testTag("assistant-activity-step:${operation.id}:${step.id}"), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    val status = when (step.status) {
                        "running" -> if (operation.suspended) "正在停止" else "进行中"
                        "completed" -> "已完成"; "failed" -> "没成功"; "interrupted" -> "已中断"; else -> "待确认"
                    }
                    PText("$status · ${step.label}", style = Pocket.type.bodySmall, color = if (step.status == "failed") c.ink else c.inkMuted)
                    step.detail?.takeIf { it.isNotBlank() }?.let { PText(it, style = Pocket.type.caption, color = c.inkMuted) }
                }
            } }
        } }
        PExpand(!expanded && view.hint != null) {
            PText(view.hint.orEmpty(), Modifier.padding(bottom = 6.dp).testTag("assistant-activity-hint:${operation.id}"), style = Pocket.type.caption, color = c.inkMuted)
        }
    }
}
