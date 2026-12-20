package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*

/** How a link reads from the conversation [chat] it is shown in: where the work went, or where it came from. */
internal fun collabLabel(link: CollabLink, chat: ChatEntity?): String {
    val outward = link.from.isOf(chat)
    return when {
        link.handoff && outward -> "交给 ${link.to.name}"
        link.handoff -> "接自 ${link.from.name}"
        outward -> "派给 ${link.to.name}"
        else -> "${link.from.name} 派来的任务"
    }
}

/** How the far end stands, in a word. */
internal fun collabStatus(link: CollabLink): String = when (link.status) {
    "starting" -> "正在开始"
    "running" -> "进行中"
    "waiting" -> "等你确认"
    "completed" -> "已完成"
    "interrupted" -> "已停止"
    else -> "没有完成"
}

/** Why the far end could not be begun, where the computer said. */
internal fun collabFailure(link: CollabLink): String? = when (link.error) {
    null -> null
    "agent_not_installed" -> "电脑上未安装 ${link.to.name}"
    "agent_auth_required" -> "${link.to.name} 还没有登录，请先在电脑上登录"
    "agent_start_failed", "agent_adapter_missing" -> "${link.to.name} 没有启动起来"
    "runtime_offline", "runtime_unavailable" -> "${link.to.name} 在电脑上没有运行"
    "rejected" -> if (link.handoff) "这条对话里还没有可以交接的内容" else "电脑没有接受这次请求"
    else -> "没能开始"
}

/** The end of [link] that is not [chat]: the conversation a tap on the link leads to. */
internal fun collabOther(link: CollabLink, chat: ChatEntity?): CollabEnd = if (link.from.isOf(chat)) link.to else link.from

/**
 * The conversations this one works with, above the composer: one capsule each, led by the other agent's mark, which is
 * at work while the far end is. A tap opens what there is to say of the link.
 */
@Composable
internal fun CollabStrip(links: List<CollabLink>, chat: ChatEntity, modifier: Modifier = Modifier, onOpen: (CollabLink) -> Unit) {
    val arrivals = rememberPocketArrivals(chat.key.encoded)
    Row(modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).testTag("collab-strip").padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        links.forEach { link -> key(link.id) {
            CollabChip(link, chat, Modifier.pocketArrival(arrivals, link.id, origin = TransformOrigin(0f, 1f))) { onOpen(link) }
        } }
    }
}

@Composable
private fun CollabChip(link: CollabLink, chat: ChatEntity, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val other = collabOther(link, chat)
    val waiting = link.status == "waiting"
    val failed = link.status == "failed"
    val fill by animateColorAsState(when { waiting -> c.warningSoft; failed -> c.dangerSoft; else -> c.fillStrong.copy(alpha = .75f) },
        PocketMotion.color<Color>().orSnap(motion), label = "collab-chip-fill")
    val ink by animateColorAsState(when { waiting -> c.warning; failed -> c.onDangerSoft; else -> c.ink },
        PocketMotion.color<Color>().orSnap(motion), label = "collab-chip-ink")
    val label = collabLabel(link, chat)
    val status = collabStatus(link)
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) .94f else 1f, pocketPressSpring(), label = "collab-chip")
    // The finger has a full row's height; the capsule that answers it is as tall as the composer's own.
    Box(modifier.heightIn(min = 44.dp).clickable(interactionSource = interaction, indication = null, role = Role.Button, onClick = onClick)
        .testTag("collab-chip:${link.id}").semantics(mergeDescendants = true) { contentDescription = tr(label); stateDescription = tr(status) },
        contentAlignment = Alignment.Center) {
        Row(Modifier.height(34.dp).graphicsLayer { scaleX = scale; scaleY = scale }.clip(PocketRadii.capsule).background(fill)
            .padding(start = 9.dp, end = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            // A failed start has nobody at the far end: the mark goes quiet with the words.
            PAgentMark(other.agent, Modifier.size(16.dp), tint = if (failed) ink else Color.Unspecified, working = link.underWay && !waiting)
            PText(label, Modifier.widthIn(max = 168.dp).clearAndSetSemantics { }, style = Pocket.type.label, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
            CollabStatusMark(link, ink)
        }
    }
}

/** How the far end stands, drawn: nothing while it works (its mark is moving), a dot while it waits, a tick when it is done. */
@Composable
private fun CollabStatusMark(link: CollabLink, ink: Color) {
    val c = Pocket.colors
    PSwap(link.status, contentAlignment = Alignment.Center, blur = 0.dp, scale = .5f, label = "collab-status") { status ->
        when (status) {
            "waiting" -> Box(Modifier.size(7.dp).background(c.warning, CircleShape))
            "completed" -> PIcon(PocketIcons.Check, null, Modifier.size(14.dp), tint = c.positive)
            "failed" -> PIcon(PocketIcons.ErrorOutline, null, Modifier.size(14.dp), tint = ink)
            "interrupted" -> PIcon(PocketIcons.StopCircle, null, Modifier.size(14.dp), tint = c.inkMuted)
            else -> Spacer(Modifier.size(0.dp))
        }
    }
}

/** Two agents and the way between them: who gave, who took, and whether the taker is at work. */
@Composable
private fun CollabPair(link: CollabLink, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    val travel = rememberGlyphLoop(link.underWay && link.status != "waiting", 1400)
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        CollabParty(link.from, working = false, Modifier.weight(1f))
        // Three dots that run from the giver to the taker while the taker works, and rest when it does not.
        Row(Modifier.padding(horizontal = 4.dp).testTag("collab-way"), horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
            repeat(3) { index ->
                Box(Modifier.size(5.dp).graphicsLayer {
                    val at = (travel.value * 3f - index).let { if (it < 0f) it + 3f else it }
                    alpha = if (!link.underWay || link.status == "waiting") .35f else .25f + .75f * (1f - (at / 3f).coerceIn(0f, 1f))
                }.background(if (link.status == "failed") c.danger else c.inkMuted, CircleShape))
            }
            PIcon(PocketIcons.ArrowForward, null, Modifier.size(15.dp), tint = c.inkMuted)
        }
        CollabParty(link.to, working = link.underWay && link.status != "waiting", Modifier.weight(1f))
    }
}

@Composable
private fun CollabParty(end: CollabEnd, working: Boolean, modifier: Modifier = Modifier) {
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        PAgentWell(end.agent, selected = true, size = 46.dp, working = working)
        PText(end.name, style = Pocket.type.label, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
        if (end.title.isNotBlank()) PText(end.title, style = Pocket.type.caption, color = Pocket.colors.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
    }
}

/**
 * What there is to say of one link: the two agents, how the far end stands, what was asked of it and what it answered.
 * From here the other conversation is opened, and what a task came to is taken back into the message being written.
 */
@Composable
internal fun CollabDetailSheet(link: CollabLink, chat: ChatEntity, onDismiss: () -> Unit, onOpen: (CollabEnd) -> Unit, onTakeBack: (String) -> Unit) {
    val c = Pocket.colors
    val other = collabOther(link, chat)
    val outward = link.from.isOf(chat)
    PSheet(collabLabel(link, chat), onDismiss, maxHeightFraction = .78f) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).testTag("collab-detail").padding(horizontal = 20.dp).padding(bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)) {
            CollabPair(link, Modifier.padding(top = 4.dp))
            val failure = collabFailure(link)
            Row(Modifier.align(Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                PSwapText(collabStatus(link), Modifier.testTag("collab-detail-status"), style = Pocket.type.label,
                    color = when (link.status) { "waiting" -> c.warning; "failed" -> c.danger; "completed" -> c.positive; else -> c.inkMuted })
                if (link.by == "agent") PBadge("${link.from.name} 自己派的", dense = true)
            }
            if (failure != null) PText(failure, Modifier.fillMaxWidth().testTag("collab-detail-failure"), style = Pocket.type.bodySmall, color = c.danger)
            if (link.status == "waiting") PText("${link.to.name} 在等你确认一步操作，打开那条对话处理。", style = Pocket.type.bodySmall, color = c.warning)
            if (link.note.isNotBlank()) CollabQuote(if (link.handoff) "交代的话" else "任务", link.note, "collab-detail-note")
            val result = link.result?.takeIf { it.isNotBlank() && !link.underWay }
            if (result != null) CollabQuote(if (link.handoff) "最近的回答" else "结果", result, "collab-detail-result")
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                // What a task came to goes back to where it was given, as the start of the next message there.
                if (result != null && outward && !link.handoff) PButton("带回结果", { onTakeBack(result); onDismiss() }, Modifier.weight(1f).testTag("collab-take-back"),
                    kind = PButtonKind.Secondary, leading = PocketIcons.Reply)
                PButton("打开对话", { onOpen(other); onDismiss() }, Modifier.weight(1f).testTag("collab-open"), enabled = other.begun, leading = PocketIcons.ArrowForward)
            }
        }
    }
}

@Composable
private fun CollabQuote(title: String, text: String, tag: String) {
    var open by rememberSaveable(tag, text) { mutableStateOf(false) }
    val long = text.length > 320 || text.count { it == '\n' } > 5
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        PText(title, style = Pocket.type.labelSmall, color = Pocket.colors.inkMuted)
        Column(Modifier.fillMaxWidth().clip(PocketRadii.control).background(Pocket.colors.sunken)
            .then(if (long) Modifier.pocketPressable(role = Role.Button, pressedScale = .99f) { open = !open } else Modifier)
            .padding(horizontal = 14.dp, vertical = 10.dp).pocketResize()) {
            PText(text, Modifier.testTag(tag), style = Pocket.type.bodySmall, maxLines = if (open || !long) Int.MAX_VALUE else 6, overflow = TextOverflow.Ellipsis, translate = false)
            if (long) PText(if (open) "收起" else "展开全文", Modifier.padding(top = 6.dp), style = Pocket.type.caption, color = Pocket.colors.accent)
        }
    }
}

/**
 * Hands the conversation to another agent, or gives another agent a task from it: which of the two, who, and what to
 * say. The agents are those the computer can run, each by its own mark; the conversation's own agent is offered too,
 * since a fresh conversation of the same agent is a way on as well.
 */
@Composable
internal fun CollabSheet(s: PocketState, initialKind: String, onDismiss: () -> Unit, onStart: (kind: String, agent: String, note: String) -> Unit) {
    val c = Pocket.colors
    val chat = s.selected ?: return
    val agents = remember(s.agents) { s.collabAgents() }
    var kind by rememberSaveable { mutableStateOf(initialKind) }
    // The one most likely meant: another agent than the one this conversation is with.
    var chosen by rememberSaveable { mutableStateOf(agents.firstOrNull { it.first != chat.agent }?.first ?: agents.first().first) }
    var note by rememberSaveable { mutableStateOf("") }
    val handoff = kind == "handoff"
    val name = agents.firstOrNull { it.first == chosen }?.second ?: agentDisplayName(chosen)
    PSheet(if (handoff) "交给其他 Agent" else "派一个任务", onDismiss, maxHeightFraction = .86f) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).testTag("collab-sheet").padding(horizontal = 16.dp).padding(bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            PSegmented(listOf("接力", "派任务"), if (handoff) 0 else 1, { kind = if (it == 0) "handoff" else "delegate" }, Modifier.fillMaxWidth().testTag("collab-kind"),
                enabled = !s.collabPending, icons = listOf(PocketIcons.Handoff, PocketIcons.Delegate))
            PSwapText(if (handoff) "带着这条对话说过的内容，换一个 Agent 接着做。原对话不动。" else "另开一条对话去做一件事，做完可以把结果带回这里。",
                Modifier.padding(horizontal = 4.dp), style = Pocket.type.caption, color = c.inkMuted, maxLines = 2)
            Column(Modifier.fillMaxWidth().selectableGroup(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                agents.forEach { (id, label) -> key(id) {
                    val info = s.agents.firstOrNull { it.id == id }
                    CreationAgentRow(id, label, info?.let(::creationAgentNote), chosen == id, !s.collabPending, Modifier.testTag("collab-agent:$id"),
                        caution = info?.reason == AgentUnavailableException.AuthRequired || info?.reason == AgentUnavailableException.StartFailed,
                        running = info?.online == true && info.reason == null) { chosen = id }
                } }
            }
            PTextField(note, { note = it.take(4000) }, Modifier.fillMaxWidth().testTag("collab-note"), enabled = !s.collabPending, minLines = 2, maxLines = 6,
                placeholder = if (handoff) "接下来做什么（可不填）" else "要它做什么")
            // Asked, the sheet has done its part: the link arrives on the page under it and says how the far end gets on.
            PButton(if (handoff) "交给 $name" else "派给 $name", { onStart(kind, chosen, note); onDismiss() }, Modifier.fillMaxWidth().testTag("collab-start"),
                enabled = !s.collabPending && s.canCollaborate(chat) && (handoff || note.isNotBlank()), busy = s.collabPending,
                leading = if (handoff) PocketIcons.Handoff else PocketIcons.Delegate)
        }
    }
}

/**
 * Where a conversation comes from, above the message that begins it: the agent it was handed over by, or the one that
 * gave it its task. What Pocket carried over for the agent is not the reader's words, and opens only when asked for.
 */
@Composable
internal fun PocketContextCard(context: PocketContext, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    var open by rememberSaveable(context.title, context.from) { mutableStateOf(false) }
    val turn by animateFloatAsState(if (open) 180f else 0f, PocketMotion.glyph<Float>().orSnap(rememberPocketMotion()), label = "context-chevron")
    val from = context.from.ifBlank { agentDisplayName(context.agent) }
    val label = if (context.handoff) "接自 $from" else "$from 派来的任务"
    Column(modifier.widthIn(max = 320.dp).clip(PocketRadii.control).background(c.sunken).testTag("pocket-context")
        .pocketPressable(role = Role.Button, pressedScale = .985f, enabled = context.body.isNotBlank()) { open = !open }
        .semantics { stateDescription = tr(if (open) "已展开" else "已收起") }.padding(horizontal = 12.dp, vertical = 9.dp).pocketResize()) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PAgentMark(context.agent, Modifier.size(16.dp))
            Column(Modifier.weight(1f, fill = false)) {
                PText(label, style = Pocket.type.label, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (context.title.isNotBlank()) PText(context.title, style = Pocket.type.caption, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
            }
            if (context.body.isNotBlank()) PIcon(PocketIcons.ExpandMore, null, Modifier.size(16.dp).graphicsLayer { rotationZ = turn }, tint = c.inkMuted)
        }
        PExpand(open) {
            Column(Modifier.padding(top = 8.dp).heightIn(max = 220.dp).verticalScroll(rememberScrollState())) {
                PText("带过去的内容", style = Pocket.type.labelSmall, color = c.inkMuted)
                PText(context.body, Modifier.padding(top = 4.dp).testTag("pocket-context-body"), style = Pocket.type.caption, color = c.inkMuted, translate = false)
            }
        }
    }
}

/** A line of a menu that leads to working with another agent, with the icon of its kind. */
internal fun collabMenuIcon(kind: String): ImageVector = if (kind == "handoff") PocketIcons.Handoff else PocketIcons.Delegate
