package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.AgentMode
import dev.codexpocket.app.data.AgentModes

/**
 * Who answers the conversation in front, where it is not Codex: the other agent's name as the computer gives it. It is
 * set at the root, above the overlays, so a page or a sheet opened over the conversation reads it too.
 */
internal val LocalConversationAgent = staticCompositionLocalOf<String?> { null }

/** The name to say where whoever answers the conversation is spoken of. */
internal val conversationAgent: String
    @Composable @ReadOnlyComposable get() = LocalConversationAgent.current ?: "Codex"

/**
 * The modes the conversation's agent offers, the one in force marked: the popover of the permissions it stands in
 * for. A mode that never asks is said to be one, in the caution colour, and is as open to choosing as the others.
 * [note] is why nothing can be chosen just now.
 */
@Composable
internal fun AgentModePanel(agent: String, modes: AgentModes, enabled: Boolean, note: String?, onDismiss: () -> Unit, onSelect: (String) -> Unit,
    anchor: Rect? = null) {
    val c = Pocket.colors
    val current = modes.currentMode
    PocketAnchoredMenu("模式", onDismiss, anchor, widthDp = 288f, alignStart = true) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).testTag("agent-mode-panel").padding(2.dp)) {
            Column(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 6.dp)) {
                PText("$agent 的模式", style = Pocket.type.labelSmall, color = c.inkMuted, modifier = Modifier.semantics { heading() })
                if (current != null) PText(current.name, style = Pocket.type.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
                else PText("尚未选择模式", style = Pocket.type.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (current?.skipsConfirmation == true) PText("此模式下 $agent 不会请你确认", Modifier.padding(horizontal = 10.dp, vertical = 4.dp)
                .testTag("agent-mode-caution").semantics { liveRegion = LiveRegionMode.Polite }, style = Pocket.type.caption, color = c.warning)
            if (note != null) PText(note, Modifier.padding(horizontal = 10.dp, vertical = 4.dp).testTag("agent-mode-note"),
                style = Pocket.type.caption, color = c.inkMuted)
            Column(Modifier.fillMaxWidth().selectableGroup()) {
                modes.available.forEach { mode -> key(mode.id) {
                    val selected = mode.id == modes.current
                    AgentModeRow(mode, selected, enabled && !selected) { onSelect(mode.id) }
                } }
            }
            PText("仅影响当前会话", Modifier.padding(horizontal = 10.dp, vertical = 6.dp), style = Pocket.type.caption, color = c.inkMuted)
        }
    }
}

/** One mode: what its agent calls it and says of it, in the agent's words. */
@Composable
private fun AgentModeRow(mode: AgentMode, selected: Boolean, enabled: Boolean, onClick: () -> Unit) {
    val c = Pocket.colors
    val caution = mode.skipsConfirmation
    val ink = when { caution && (enabled || selected) -> c.warning; enabled || selected -> c.ink; else -> c.inkMuted }
    val fill by animateColorAsState(when { !selected -> Color.Transparent; caution -> c.warningSoft; else -> c.fillStrong.copy(alpha = .6f) },
        PocketMotion.color<Color>().orSnap(rememberPocketMotion()), label = "agent-mode-fill")
    Row(Modifier.fillMaxWidth().heightIn(min = 54.dp).clip(RoundedCornerShape(12.dp)).background(fill).testTag("agent-mode:${mode.id}")
        .pocketSelectable(selected, enabled, Role.RadioButton, pressedScale = .97f, highlight = true, onClick = onClick)
        .semantics { stateDescription = tr(if (selected) "已选择" else if (!enabled) "不可选择" else "可选择") }
        .padding(start = 10.dp, end = 10.dp, top = 5.dp, bottom = 5.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        PIcon(if (caution) PocketIcons.ErrorOutline else PocketIcons.ShieldCheck, null, Modifier.size(18.dp), tint = ink)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            PText(mode.name, style = Pocket.type.body, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis, translate = false)
            if (mode.description.isNotBlank()) PText(mode.description, style = Pocket.type.caption, color = if (caution && (enabled || selected)) c.warning else c.inkMuted,
                maxLines = 2, overflow = TextOverflow.Ellipsis, translate = false)
        }
        if (selected) PIcon(PocketIcons.Check, "当前模式", Modifier.size(16.dp), tint = ink)
    }
}
