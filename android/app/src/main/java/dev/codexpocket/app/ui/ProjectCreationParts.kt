package dev.codexpocket.app.ui

import dev.codexpocket.app.ui.kit.*
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.AgentInfo
import dev.codexpocket.app.data.AgentUnavailableException
import dev.codexpocket.app.data.CodexAgent

/** The page's own bar, as every pushed page has it: the way out, then the title. */
@Composable
internal fun CreationHeader(title: String, icon: ImageVector, enabled: Boolean, onClose: () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        ActionIcon(icon, "关闭", enabled, onClose)
        PText(title, Modifier.weight(1f).padding(horizontal = 8.dp).semantics { heading() }, style = Pocket.type.titleLarge,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** Which computer the conversation will start on, and whether it can be reached. */
@Composable
internal fun CreationComputer(name: String, online: Boolean, modifier: Modifier = Modifier, icon: ImageVector = PocketIcons.Computer) {
    val c = Pocket.colors
    val connecting = LocalConnectionLoading.current
    val connectivity by animateColorAsState(if (online) c.positive else c.danger,
        PocketMotion.color<Color>().orSnap(rememberPocketMotion()), label = "project-connectivity")
    Row(modifier.fillMaxWidth().height(48.dp).clip(PocketRadii.capsule).background(c.sunken).padding(horizontal = 16.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        PIcon(icon, null, Modifier.size(17.dp), tint = c.inkMuted)
        PText(name.ifBlank { "当前电脑" }, Modifier.weight(1f), style = Pocket.type.labelSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (connecting) PSpinner(Modifier.size(12.dp)) else Box(Modifier.size(6.dp).background(connectivity, CircleShape))
        PSwapText(if (connecting) "连接中" else if (online) "已连接" else "未连接", style = Pocket.type.labelSmall, color = c.inkMuted, contentAlignment = Alignment.CenterEnd)
    }
}

/** An existing directory or a new one. The selection slides and can be dragged; it is silent, the page says what changed. */
@Composable
internal fun CreationDirectorySwitch(selected: Boolean, enabled: Boolean, onSelect: (Boolean) -> Unit) {
    PSegmented(listOf("已有目录", "新建目录"), if (selected) 1 else 0, { onSelect(it == 1) }, enabled = enabled,
        icons = listOf(PocketIcons.FolderOpen, PocketIcons.Add), itemHeight = 48.dp, haptic = null)
}

/** A folder in a round well. It tips and settles each time [pulse] changes, and takes the accent when it is the chosen one. */
@Composable
internal fun CreationFolderBadge(selected: Boolean, modifier: Modifier = Modifier, icon: ImageVector = PocketIcons.FolderOpen, pulse: Any? = selected) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val well by animateColorAsState(if (selected) c.accentSoft else c.sunken, PocketMotion.color<Color>().orSnap(motion), label = "folder-well")
    val ink by animateColorAsState(if (selected) c.accent else c.inkMuted, PocketMotion.color<Color>().orSnap(motion), label = "folder-ink")
    val tip = remember { Animatable(0f) }
    val first = remember { booleanArrayOf(true) }
    LaunchedEffect(pulse, motion) {
        if (first[0]) { first[0] = false; return@LaunchedEffect }
        if (!motion || !selected) { tip.snapTo(0f); return@LaunchedEffect }
        tip.snapTo(1f)
        tip.animateTo(0f, PocketSprings.bouncy(.42f))
    }
    Box(modifier.size(38.dp).background(well, CircleShape), contentAlignment = Alignment.Center) {
        PIcon(icon, null, Modifier.size(19.dp).graphicsLayer {
            rotationZ = -tip.value * 12f
            scaleX = 1f + tip.value * .1f; scaleY = scaleX
        }, tint = ink)
    }
}

/** One thing that can be chosen: its badge, its name, where it is, and a tick that arrives when it is the one. */
@Composable
internal fun CreationChoiceRow(title: String, subtitle: String?, selected: Boolean, enabled: Boolean, modifier: Modifier = Modifier,
    icon: ImageVector = PocketIcons.FolderOpen, translate: Boolean = true, onClick: () -> Unit) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val fill by animateColorAsState(if (selected) c.accentSoft.copy(alpha = .42f) else Color.Transparent,
        PocketMotion.color<Color>().orSnap(motion), label = "choice-fill")
    val tick by animateFloatAsState(if (selected) 1f else 0f, PocketMotion.glyph<Float>().orSnap(motion), label = "choice-tick")
    Row(modifier.fillMaxWidth().heightIn(min = 56.dp).graphicsLayer { alpha = if (enabled) 1f else .5f }.clip(PocketRadii.control).background(fill)
        .pocketSelectable(selected, enabled, Role.RadioButton, pressedScale = .985f, highlight = true, onClick = onClick)
        .padding(horizontal = 10.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        CreationFolderBadge(selected, icon = icon)
        Column(Modifier.weight(1f)) {
            PText(title, style = Pocket.type.body, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = translate)
            if (!subtitle.isNullOrBlank()) PText(subtitle, style = Pocket.type.caption, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        PIcon(PocketIcons.Check, null, Modifier.size(18.dp).graphicsLayer { alpha = tick.coerceIn(0f, 1f); scaleX = .5f + .5f * tick; scaleY = scaleX },
            tint = c.accent)
    }
}

/**
 * One agent a conversation can be given to: its own mark in a well, its name, and what is worth saying of it just now.
 * The row takes the agent's colour when it is the chosen one, and a running agent says so with a lit dot; what stands
 * in the way of one ([caution]) is in the caution colour, since the reader can do something about it.
 */
@Composable
internal fun CreationAgentRow(agent: String, name: String, note: String?, selected: Boolean, enabled: Boolean, modifier: Modifier = Modifier,
    caution: Boolean = false, running: Boolean = false, onClick: () -> Unit) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val own = AgentLooks.accent(agent)
    val fill by animateColorAsState(if (selected) own?.copy(alpha = .1f) ?: c.accentSoft.copy(alpha = .42f) else Color.Transparent,
        PocketMotion.color<Color>().orSnap(motion), label = "agent-row-fill")
    val tick by animateFloatAsState(if (selected) 1f else 0f, PocketMotion.glyph<Float>().orSnap(motion), label = "agent-row-tick")
    Row(modifier.fillMaxWidth().heightIn(min = 60.dp).graphicsLayer { alpha = if (enabled) 1f else .5f }.clip(PocketRadii.control).background(fill)
        .pocketSelectable(selected, enabled, Role.RadioButton, pressedScale = .985f, highlight = true, onClick = onClick)
        .padding(horizontal = 10.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        PAgentWell(agent, selected)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            PText(name, style = Pocket.type.body, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
            if (!note.isNullOrBlank()) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                if (running) Box(Modifier.size(6.dp).background(c.positive, CircleShape))
                PText(note, style = Pocket.type.caption, color = if (caution) c.warning else c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        PIcon(PocketIcons.Check, null, Modifier.size(18.dp).graphicsLayer { alpha = tick.coerceIn(0f, 1f); scaleX = .5f + .5f * tick; scaleY = scaleX },
            tint = own ?: c.accent)
    }
}

/** The agents a new conversation can be given to, and the ones the computer knows of but cannot run as things are. */
internal data class CreationAgents(val offered: List<AgentInfo> = emptyList(), val others: List<AgentInfo> = emptyList())

/** An agent is offered where its program is on the computer and this installation can run it; one that failed to start last time may be tried again. */
internal fun creationAgents(agents: List<AgentInfo>): CreationAgents =
    agents.partition { it.installed && it.reason != AgentUnavailableException.AdapterMissing }.let { (offered, others) -> CreationAgents(offered, others) }

/** What is worth saying of an agent in a few words: why it cannot be chosen, what became of its last start, or that it is running. */
internal fun creationAgentNote(agent: AgentInfo): String? = when {
    agent.reason == AgentUnavailableException.AdapterMissing -> "电脑端 Pocket 需要更新"
    agent.reason == AgentUnavailableException.StartFailed -> "上次没有启动起来"
    agent.reason == AgentUnavailableException.AuthRequired -> "电脑上未登录"
    !agent.installed -> "电脑上未安装"
    agent.online -> "运行中"
    else -> null
}

/**
 * Who takes the new conversation: Codex, or another agent this computer has. The ones it cannot run are not choices;
 * they are named under a fold, each with why, so that what could be had is known.
 */
@Composable
internal fun CreationAgentSection(agents: CreationAgents, chosen: String, enabled: Boolean, modifier: Modifier = Modifier, onChoose: (String) -> Unit) {
    val c = Pocket.colors
    var more by rememberSaveable { mutableStateOf(false) }
    PSection("由谁来做", modifier.testTag("creation-agents")) {
        Column(Modifier.selectableGroup(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            CreationAgentRow(CodexAgent, "Codex", null, chosen == CodexAgent, enabled, Modifier.testTag("creation-agent:$CodexAgent")) { onChoose(CodexAgent) }
            agents.offered.forEach { agent -> key(agent.id) {
                CreationAgentRow(agent.id, agent.name, creationAgentNote(agent), chosen == agent.id, enabled, Modifier.testTag("creation-agent:${agent.id}"),
                    caution = agent.reason == AgentUnavailableException.AuthRequired || agent.reason == AgentUnavailableException.StartFailed,
                    running = agent.online && agent.reason == null) { onChoose(agent.id) }
            } }
        }
        if (agents.others.isNotEmpty()) {
            PDivider(Modifier.padding(horizontal = 10.dp, vertical = 2.dp), c.line.copy(alpha = .55f))
            val turn by animateFloatAsState(if (more) 180f else 0f, PocketMotion.glyph<Float>().orSnap(rememberPocketMotion()), label = "agents-more-chevron")
            Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).clip(PocketRadii.control).pocketPressable(role = Role.Button, pressedScale = .985f) { more = !more }
                .testTag("creation-agents-more").padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PText(if (more) "收起" else "更多 Agent", Modifier.weight(1f), style = Pocket.type.labelSmall, color = c.inkMuted)
                PText(agents.others.size.toString(), style = Pocket.type.labelSmall, color = c.inkMuted, translate = false)
                PIcon(PocketIcons.ExpandMore, null, Modifier.size(17.dp).graphicsLayer { rotationZ = turn }, tint = c.inkMuted)
            }
            PExpand(more) {
                Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp).padding(bottom = 6.dp).testTag("creation-agents-others")) {
                    agents.others.forEach { agent -> key(agent.id) {
                        Row(Modifier.fillMaxWidth().heightIn(min = 40.dp).testTag("creation-agent-other:${agent.id}"), verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            PAgentMark(agent.id, Modifier.size(17.dp), tint = c.inkMuted)
                            PText(agent.name, Modifier.weight(1f), style = Pocket.type.body, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                translate = false)
                            PText(creationAgentNote(agent).orEmpty(), style = Pocket.type.caption, color = c.inkMuted, maxLines = 1)
                        }
                    } }
                }
            }
        }
    }
}

/** A quiet action inside a group: a glyph that answers the tap, and a label. */
@Composable
internal fun CreationInlineAction(icon: ImageVector, label: String, enabled: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val taps = rememberPTaps()
    PTextAction(taps.then(onClick), modifier, enabled) {
        Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically) {
            PTapIcon(icon, taps.count, Modifier.size(16.dp))
            PSwapText(label, style = Pocket.type.labelSmall)
        }
    }
}

/**
 * The page's one decision. The label keeps to the left and what will happen sits at the right: an
 * arrow that leans forward when pressed, and a turning arc for as long as the work is in flight.
 */
@Composable
internal fun CreationSubmit(label: String, busy: Boolean, enabled: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val live = enabled || busy
    val fill by animateColorAsState(if (live) c.solid else c.fillStrong, PocketMotion.color<Color>().orSnap(motion), label = "submit-fill")
    val ink by animateColorAsState(if (live) c.onSolid else c.inkMuted, PocketMotion.color<Color>().orSnap(motion), label = "submit-ink")
    val taps = rememberPTaps()
    Row(modifier.fillMaxWidth().heightIn(min = 54.dp).clip(PocketRadii.capsule).background(fill)
        .pocketPressable(enabled, Role.Button, haptic = PocketHaptic.Tap, tint = c.onSolid, onClick = taps.then(onClick))
        .padding(horizontal = 22.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        ProvidePInk(ink, Pocket.type.label) {
            PSwapText(label, Modifier.weight(1f))
            // Turns only while the request is in flight; the arrow is back as soon as it ends.
            if (busy) PLoopGlyph(MotionGlyphs.Spin, true, Modifier.size(20.dp), ink, millis = 900)
            else PTapIcon(PocketIcons.ArrowForward, taps.count, Modifier.size(20.dp))
        }
    }
}
