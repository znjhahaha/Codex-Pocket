package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlin.math.roundToInt

/**
 * Commands a conversation left running are a capsule above the composer and, behind it, a panel: what each one is,
 * what it is printing now, how much of the computer it is using, and a way to stop it. The capsule appears only for
 * something that is still going after its turn, or that has been going a while; a command that is over in a moment
 * is the transcript's business.
 */
@Composable
internal fun TerminalsCapsule(count: Int, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val c = Pocket.colors
    PocketGlassSurface(modifier.testTag("terminals-capsule").semantics { contentDescription = tr("$count 个终端在运行") },
        shape = PocketRadii.capsule, onClick = onClick, dense = true) {
        Row(Modifier.heightIn(min = 36.dp).padding(start = 11.dp, end = 13.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            ProvidePInk(c.ink) {
                NativeActivityIcon(PocketIcons.Terminal, running = true, tint = c.ink)
                PRollingNumber(count.toDouble(), "$count", style = Pocket.type.label.copy(fontFeatureSettings = "tnum")) { it.roundToInt().toString() }
                PText("终端", style = Pocket.type.label, maxLines = 1)
                TerminalPulse()
            }
        }
    }
}

/** The small light that says a process is alive: it breathes, and holds still when motion is off. */
@Composable
internal fun TerminalPulse(modifier: Modifier = Modifier, alive: Boolean = true) {
    val c = Pocket.colors
    val breath = if (alive && rememberPocketMotion()) rememberInfiniteTransition(label = "terminal-pulse")
        .animateFloat(.35f, 1f, infiniteRepeatable(tween(900, easing = PocketMotion.EaseInOut), RepeatMode.Reverse), label = "terminal-breath") else null
    Box(modifier.size(7.dp).graphicsLayer { alpha = breath?.value ?: 1f; val s = .8f + .2f * (breath?.value ?: 1f); scaleX = s; scaleY = s }
        .clip(CircleShape).background(if (alive) c.positive else c.inkFaint))
}

@Composable
internal fun TerminalsSheet(s: PocketState, onStop: (String) -> Unit, onDismiss: () -> Unit, onPreview: ((Int) -> Unit)? = null) {
    val chat = s.selected?.key
    val terminals = ConversationTerminals.shown(s.terminals, s.timeline, chat, s.terminals.readAt)
    val checked = s.terminals.chat == chat && s.terminals.supported == true
    val canStop = checked && s.online && s.supports(ConversationTerminals.STOP) && s.selected?.conflict == false && !s.uncertainSend
    PSheet("运行中的终端", onDismiss, subtitle = when {
        terminals.isEmpty() -> null
        checked -> "${terminals.size} 个 · 留在电脑上继续运行"
        else -> "按对话记录 · 可能已经结束"
    }, maxHeightFraction = .82f) {
        val entrance = rememberPocketEntrance()
        // The last one stopped, the list gives way to the empty page instead of blinking out.
        PSwap(terminals.isEmpty(), Modifier.weight(1f, fill = false), contentAlignment = Alignment.TopCenter, blur = 5.dp, scale = .97f, label = "terminals") { none ->
            if (none) TerminalsEmpty()
            else LazyColumn(Modifier.testTag("terminals-list"),
                contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 20.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)) {
                itemsIndexed(terminals, key = { _, terminal -> terminal.processId }) { index, terminal ->
                    Box(Modifier.animateItem().pocketEntrance(entrance, index)) {
                        TerminalCard(terminal, ConversationTerminals.display(s.timeline, terminal), ConversationTerminals.tail(s.timeline, terminal),
                            stopping = terminal.processId in s.terminals.stopping, canStop = canStop && terminal.listed,
                            onStop = { onStop(terminal.processId) }, onPreview = onPreview)
                    }
                }
            }
        }
    }
}

@Composable
private fun TerminalsEmpty() {
    val c = Pocket.colors
    Column(Modifier.fillMaxWidth().padding(horizontal = 28.dp, vertical = 28.dp).testTag("terminals-empty"),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.size(52.dp).pocketBubblePop(TransformOrigin.Center).clip(CircleShape).background(c.sunken), contentAlignment = Alignment.Center) {
            PIcon(PocketIcons.Terminal, null, Modifier.size(24.dp), tint = c.inkMuted)
        }
        PText("没有在运行的终端", style = Pocket.type.titleSmall)
        PText("Codex 留在后台的命令，比如开发服务器和监听任务，会出现在这里。", style = Pocket.type.bodySmall, color = c.inkMuted,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center)
    }
}

@Composable
private fun TerminalCard(terminal: RunningTerminal, command: String, tail: String, stopping: Boolean, canStop: Boolean,
    onStop: () -> Unit, onPreview: ((Int) -> Unit)?) {
    val c = Pocket.colors
    var confirming by remember(terminal.processId) { mutableStateOf(false) }
    // The offer to confirm is withdrawn by itself: a second tap long afterwards should not stop anything.
    LaunchedEffect(confirming) { if (confirming) { pocketPause(4_000); confirming = false } }
    val ports = remember(tail, command) { ConversationTerminals.served(command, tail).take(2) }
    PCard(Modifier.testTag("terminal-${terminal.processId}"), color = c.surface, padding = PaddingValues(14.dp), spacing = 10.dp,
        border = androidx.compose.foundation.BorderStroke(1.dp, c.line.copy(alpha = .55f))) {
        Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(Modifier.padding(top = 2.dp).size(28.dp).clip(PocketRadii.chip).background(c.sunken), contentAlignment = Alignment.Center) {
                NativeActivityIcon(PocketIcons.Terminal, running = !stopping, tint = c.ink)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                PText(command.ifBlank { "命令" }, style = Pocket.type.mono, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    TerminalPulse(alive = terminal.listed && !stopping)
                    PSwapText(when { stopping -> "正在停止"; terminal.listed -> "运行中"; else -> "可能仍在运行" },
                        style = Pocket.type.labelSmall, color = c.inkMuted)
                    val place = terminalPlace(terminal.cwd)
                    if (place.isNotBlank()) PText("· $place", Modifier.weight(1f, fill = false), style = Pocket.type.labelSmall, color = c.inkFaint,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        // Codex reports these only for some processes, and not at once: they open when the first figure comes.
        var metered by remember(terminal.processId) { mutableStateOf(terminal.cpuPercent to terminal.rssKb) }
        if (terminal.cpuPercent != null || terminal.rssKb != null) metered = terminal.cpuPercent to terminal.rssKb
        PExpand(terminal.cpuPercent != null || terminal.rssKb != null) { Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            metered.first?.let { cpu -> TerminalMeter("CPU", cpu, String.format(java.util.Locale.ROOT, "%.0f%%", cpu)) { String.format(java.util.Locale.ROOT, "%.0f%%", it) } }
            metered.second?.let { kb -> TerminalMeter("内存", kb.toDouble(), ConversationTerminals.memory(kb)) { ConversationTerminals.memory(it.toLong()) } }
        } }
        TerminalOutput(tail)
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            if (onPreview != null) ports.forEach { port ->
                PTextAction("预览 :$port", { onPreview(port) }, Modifier.testTag("terminal-preview-$port"), leading = PocketIcons.Globe)
            }
            Spacer(Modifier.weight(1f))
            PSwap(if (stopping) 2 else if (canStop) 1 else 0, contentAlignment = Alignment.CenterEnd, blur = 4.dp, scale = .9f, label = "terminal-stop") { stage ->
                when (stage) {
                    2 -> Box(Modifier.heightIn(min = PocketSpace.touch).padding(end = 14.dp), contentAlignment = Alignment.Center) { PSpinner(Modifier.size(18.dp)) }
                    1 -> PTextAction({
                        if (confirming) { confirming = false; onStop() } else confirming = true
                    }, Modifier.testTag("terminal-stop-${terminal.processId}"), tint = c.danger, haptic = PocketHaptic.Tap) {
                        PSwapText(if (confirming) "再点一次停止" else "停止", contentAlignment = Alignment.CenterEnd)
                    }
                    else -> Unit
                }
            }
        }
    }
}

@Composable
private fun TerminalMeter(label: String, value: Double, text: String, format: (Double) -> String) {
    val c = Pocket.colors
    Row(Modifier.clip(PocketRadii.chip).background(c.sunken).padding(horizontal = 9.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        PText(label, style = Pocket.type.labelSmall, color = c.inkMuted)
        PRollingNumber(value, text, style = Pocket.type.labelSmall.copy(fontFeatureSettings = "tnum"), color = c.ink, format = format)
    }
}

/** The end of the terminal's output, kept at its last line while the reader has not scrolled away from it. */
@Composable
private fun TerminalOutput(tail: String) {
    val c = Pocket.colors
    val scroll = rememberScrollState()
    var following by remember { mutableStateOf(true) }
    LaunchedEffect(scroll.isScrollInProgress) { if (!scroll.isScrollInProgress) following = scroll.value >= scroll.maxValue - 24 }
    LaunchedEffect(tail, scroll.maxValue) { if (following) scroll.scrollTo(scroll.maxValue) }
    Box(Modifier.fillMaxWidth().clip(PocketRadii.control).background(c.sunken).heightIn(min = 44.dp, max = 168.dp)
        .testTag("terminal-output")) {
        // The first line takes the place of "nothing yet"; after that the text only grows, and is not animated.
        PSwap(tail.isBlank(), Modifier.fillMaxWidth(), contentAlignment = Alignment.TopStart, blur = 4.dp, scale = 1f, label = "terminal-output") { quiet ->
            if (quiet) PText("还没有输出", Modifier.padding(12.dp), style = Pocket.type.labelSmall, color = c.inkFaint)
            else PText(tail, Modifier.fillMaxWidth().verticalScroll(scroll).padding(horizontal = 12.dp, vertical = 10.dp),
                style = Pocket.type.mono.copy(fontSize = Pocket.type.mono.fontSize * .88f, lineHeight = Pocket.type.mono.lineHeight * .88f), color = c.inkMuted)
        }
    }
}

/** The last two parts of a working directory: the project a reader recognises, not the whole path. */
internal fun terminalPlace(cwd: String): String = cwd.trim().trimEnd('/', '\\').split('/', '\\').filter(String::isNotBlank).takeLast(2).joinToString("/")

/** The capsule's own way in and out of the row above the composer. */
@Composable
internal fun TerminalsCapsuleSlot(count: Int, onClick: () -> Unit) {
    val motion = rememberPocketMotion()
    var shown by remember { mutableIntStateOf(count) }
    if (count > 0) shown = count
    AnimatedVisibility(count > 0,
        enter = if (motion) fadeIn(tween(180)) + scaleIn(tween(220, easing = PocketMotion.EaseOut), initialScale = .86f) else fadeIn(tween(0)),
        exit = if (motion) fadeOut(tween(120)) + scaleOut(tween(140), targetScale = .9f) else fadeOut(tween(0))) {
        TerminalsCapsule(shown, onClick, Modifier.padding(bottom = 6.dp))
    }
}
