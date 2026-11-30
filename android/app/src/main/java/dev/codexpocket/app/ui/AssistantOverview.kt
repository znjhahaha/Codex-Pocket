package dev.codexpocket.app.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import java.time.Instant
import java.time.ZoneId

/** The next thing the assistant has been asked to do by itself, if any. */
internal fun AssistantSnapshot.nextSchedule(): AssistantSchedule? = schedules.filter { !it.paused && it.nextMs != null }.minByOrNull { it.nextMs!! }

internal fun assistantGreeting(nowMs: Long, zone: ZoneId = ZoneId.systemDefault()): String = when (Instant.ofEpochMilli(nowMs).atZone(zone).hour) {
    in 5..10 -> "早上好"; in 11..12 -> "中午好"; in 13..17 -> "下午好"; in 18..22 -> "晚上好"; else -> "夜深了"
}

/** Ways to begin that show what the assistant is for. A tap puts the words in the composer; it never sends. */
internal val AssistantStarters = listOf("提醒我明天上午", "看看我的项目进展", "每天早上给我一份简报", "帮我记住：")

/**
 * Everything about the assistant behind one tap on its name: what waits for the user, what it will do by itself,
 * what it is working on, what it has made and what it remembers. Each row leads to the page that already exists.
 */
@Composable
internal fun AssistantOverviewSheet(snapshot: AssistantSnapshot, presence: AssistantPresence, attention: AssistantAttention, refreshing: Boolean,
    onDismiss: () -> Unit, onAttention: () -> Unit, onHistory: () -> Unit, onRefresh: () -> Unit, navigate: (String) -> Unit) {
    val next = remember(snapshot.schedules) { snapshot.nextSchedule() }
    val files = snapshot.artifacts.size
    PSheet("口袋助理", onDismiss, subtitle = presence.description, maxHeightFraction = .86f) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).testTag("assistant-overview").padding(horizontal = 10.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)) {
            if (attention.pending > 0) PRow("${attention.pending} 项等你确认", { onDismiss(); onAttention() }, Modifier.testTag("assistant-overview:Attention"),
                PocketIcons.NotificationsNone, subtitle = attention.first, accentSelection = true, selected = true)
            PRow("计划与提醒", { onDismiss(); navigate("Plans") }, Modifier.testTag("assistant-schedules"), AssistantIcons.Schedule,
                subtitle = next?.let { "下次 ${assistantTime(it.nextMs!!, it.timezone)} · ${it.prompt}" } ?: "告诉助理“每天早上…”或“明天提醒我…”就能建一个")
            PRow("工作对话", { onDismiss(); navigate("Tasks") }, Modifier.testTag("assistant-menu:Tasks"), AssistantIcons.Tasks,
                subtitle = attention.running.size.takeIf { it > 0 }?.let { "$it 项进行中" })
            PRow("文件", { onDismiss(); navigate("Artifacts") }, Modifier.testTag("assistant-menu:Artifacts"), PocketIcons.Inventory2,
                subtitle = files.takeIf { it > 0 }?.let { "$it 份" })
            PRow("记忆", { onDismiss(); navigate("Memory") }, Modifier.testTag("assistant-menu:Memory"), AssistantIcons.Memory,
                subtitle = snapshot.memories.size.takeIf { it > 0 }?.let { "记住了 $it 条" })
            PRow("历史对话", { onDismiss(); onHistory() }, Modifier.testTag("assistant-menu:History"), PocketIcons.ChatBubbleOutline)
            PRow("助理设置", { onDismiss(); navigate("Settings") }, Modifier.testTag("assistant-menu:Settings"), AssistantIcons.Settings,
                subtitle = "称呼、语气、模型与权限")
            PDivider(Modifier.padding(vertical = 4.dp, horizontal = 10.dp))
            PRow("刷新", { onDismiss(); onRefresh() }, Modifier.testTag("assistant-menu:Refresh"), PocketIcons.Refresh, enabled = !refreshing)
        }
    }
}

/** An empty conversation: who is here, what can be asked, and what is already going on. */
@Composable
internal fun AssistantGreeting(snapshot: AssistantSnapshot, attention: AssistantAttention, nowMs: Long, onStarter: (String) -> Unit,
    onAttention: () -> Unit, navigate: (String) -> Unit) {
    val c = Pocket.colors
    val entrance = rememberPocketEntrance()
    val next = remember(snapshot.schedules) { snapshot.nextSchedule() }
    Column(Modifier.fillMaxWidth().padding(top = 28.dp, bottom = 12.dp).testTag("assistant-greeting"), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        AssistantAvatar(Modifier.pocketEntrance(entrance, 0), size = 52.dp, lively = true)
        PText("${assistantGreeting(nowMs)}，想推进哪件事？", Modifier.pocketEntrance(entrance, 1).semantics { heading() }, style = Pocket.type.headline)
        PText("直接说就行：交办一件事、定个提醒，或者让我记住点什么。做的过程和需要你决定的事，我会带回这里。",
            Modifier.pocketEntrance(entrance, 2), style = Pocket.type.body, color = c.inkMuted)
        if (attention.pending > 0 || next != null || attention.running.isNotEmpty()) AssistantCard(Modifier.pocketEntrance(entrance, 3).testTag("assistant-today")) {
            if (attention.pending > 0) PRow("${attention.pending} 项等你确认", onAttention, Modifier.testTag("assistant-today:Attention"),
                PocketIcons.NotificationsNone, subtitle = attention.first)
            if (attention.running.isNotEmpty()) PRow("${attention.running.size} 项工作进行中", { navigate("Tasks") }, Modifier.testTag("assistant-today:Tasks"), AssistantIcons.Tasks)
            if (next != null) PRow("下次 ${assistantTime(next.nextMs!!, next.timezone)}", { navigate("Plans") }, Modifier.testTag("assistant-today:Plans"),
                AssistantIcons.Schedule, subtitle = next.prompt)
        }
        @OptIn(ExperimentalLayoutApi::class)
        FlowRow(Modifier.fillMaxWidth().pocketEntrance(entrance, 4).testTag("assistant-starters"), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            AssistantStarters.forEachIndexed { index, text ->
                Box(Modifier.testTag("assistant-starter:$index").pocketPressable(role = Role.Button, pressedScale = .96f, highlight = false, haptic = PocketHaptic.Tick) { onStarter(text) }.pocketMinTouch(),
                    contentAlignment = Alignment.Center) {
                    PSurface(shape = PocketRadii.capsule, color = c.surface, border = BorderStroke(1.dp, c.line)) {
                        PText(text, Modifier.padding(horizontal = 14.dp, vertical = 8.dp), style = Pocket.type.labelSmall, color = c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
        PTextAction("设置会话资料目录", { navigate("Settings") }, Modifier.pocketEntrance(entrance, 5).testTag("assistant-initial-folder"), tint = c.inkMuted)
    }
}
