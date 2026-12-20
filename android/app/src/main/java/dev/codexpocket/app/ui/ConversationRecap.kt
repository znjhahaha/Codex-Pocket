package dev.codexpocket.app.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.delay

/** How often a conversation in front of its reader says so: a process that ends without warning loses no more than this. */
private const val RecapBeatMillis = 15_000L
/** How long a conversation has to have been read and still before an absence is closed: what a new connection replays has arrived by then. */
internal const val RecapSettleMillis = 1_500L

/** What the conversation tells its reader about their absence, and the way to put it away for good. */
internal class ConversationRecap(val summary: RecapSummary?, val dismiss: () -> Unit)

/**
 * Keeps, for [chat], when it was last in front of the reader and what was on record then ([read], [keep]), and gives
 * the absence to tell about when it comes back in front of them. In front means composed while the app is started:
 * a conversation the reader sits in is looked at all along, so nothing that happens meanwhile is ever an absence.
 * [caughtUp] says the conversation has been read from the computer again; an absence is closed a moment after,
 * with nothing in it if nothing had happened.
 */
@Composable
internal fun rememberConversationRecap(chat: ThreadKey, timeline: NativeTimeline, caughtUp: Boolean, read: (ThreadKey) -> RecapRecord?,
    keep: (ThreadKey, RecapRecord) -> Unit, now: () -> Long = System::currentTimeMillis): ConversationRecap {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var span by remember(chat) { mutableStateOf<RecapSpan?>(null) }
    val latest by rememberUpdatedState(timeline)
    val reading by rememberUpdatedState(read)
    val keeping by rememberUpdatedState(keep)
    val clock by rememberUpdatedState(now)
    val look = remember(chat) { { keeping(chat, RecapRecord(clock(), ConversationRecaps.mark(latest) ?: reading(chat)?.seen, span)) } }
    // Written as the app is stopped, not when the screen is next composed: a stopped window composes nothing until it is back.
    val front = remember(chat) { mutableStateOf(false) }
    DisposableEffect(chat, lifecycle) {
        fun leave() { if (front.value) { look(); front.value = false } }
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_START && !front.value) {
                front.value = true
                span = ConversationRecaps.arrive(reading(chat), clock())
                look()
            } else if (event == Lifecycle.Event.ON_STOP) leave()
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer); leave() }
    }
    LaunchedEffect(chat) { while (true) { delay(RecapBeatMillis); if (front.value) look() } }
    val open = span?.takeIf { it.until == null }
    LaunchedEffect(chat, open?.back, caughtUp) {
        if (open == null || !caughtUp) return@LaunchedEffect
        delay(RecapSettleMillis)
        span = ConversationRecaps.settled(latest, open)
        look()
    }
    // Counted again when a row arrives or a turn ends, never for every character of a reply being written.
    val summary = remember(span, timeline.items.size, timeline.activeTurn, timeline.completedTurns.size) { span?.let { ConversationRecaps.summary(timeline, it) } }
    val dismiss = remember(chat) { { span = null; look() } }
    return ConversationRecap(summary, dismiss)
}

/**
 * Puts an absence away once its reader has read through it: the first row not seen was in view while they were
 * reading ([reading]: a finger on the transcript, or away from its end), and the end was reached after that.
 */
@Composable
internal fun RecapReadThrough(list: LazyListState, keys: List<String>, first: String?, reading: () -> Boolean, onRead: () -> Unit) {
    val latestKeys by rememberUpdatedState(keys)
    val read by rememberUpdatedState(onRead)
    val busy by rememberUpdatedState(reading)
    LaunchedEffect(list, first) {
        if (first == null) return@LaunchedEffect
        var begun = false
        snapshotFlow {
            val at = latestKeys.indexOf(first)
            val shown = list.layoutInfo.visibleItemsInfo
            (at >= 0 && busy() && shown.any { it.index == at }) to (shown.isNotEmpty() && !list.canScrollForward)
        }.collect { (start, end) ->
            if (start) begun = true
            if (begun && end) read()
        }
    }
}

/** How long the reader was away, in the two largest units that say it. */
internal fun recapAway(millis: Long): String {
    val minutes = millis.coerceAtLeast(0) / 60_000
    val hours = minutes / 60
    val days = hours / 24
    return when {
        days > 0 -> if (hours % 24 > 0) "$days 天 ${hours % 24} 小时" else "$days 天"
        hours > 0 -> if (minutes % 60 > 0) "$hours 小时 ${minutes % 60} 分钟" else "$hours 小时"
        else -> "$minutes 分钟"
    }
}

/** What happened, a line for each kind of thing; a kind there was none of is not said. [waiting] is what waits for the reader now. */
internal fun recapLines(summary: RecapSummary, waiting: Int): List<String> = buildList {
    if (summary.commands > 0) add(if (summary.failed > 0) "运行了 ${summary.commands} 条命令，${summary.failed} 条失败" else "运行了 ${summary.commands} 条命令")
    val turns = summary.turns
    when (summary.last) {
        RecapTurn.Running -> add(if (turns > 0) "完成 $turns 轮，最后一轮仍在进行" else "这一轮仍在进行")
        RecapTurn.Failed -> add(if (turns > 0) "完成 $turns 轮，最后一轮失败" else "这一轮失败了")
        RecapTurn.Interrupted -> add(if (turns > 0) "完成 $turns 轮，最后一轮已中断" else "这一轮已中断")
        RecapTurn.Finished, null -> if (turns > 0) add("完成 $turns 轮")
    }
    if (waiting > 0) add("有 $waiting 件事等你处理")
    if (isEmpty() && summary.files.isEmpty()) add("新增 ${summary.items} 条记录")
}

/**
 * What happened while the reader was away, said once as they come back. It is a layer over the head of the
 * transcript and no row of it: nothing the reader is reading moves when it comes or goes. [onJump] goes to the first
 * row not seen; null where there is no such row to go to.
 */
@Composable
internal fun ConversationRecapCard(summary: RecapSummary?, waiting: Int, onJump: (() -> Unit)?, onDismiss: () -> Unit, modifier: Modifier = Modifier) {
    val motion = rememberPocketMotion()
    // What it last said stays on it while it leaves.
    var shown by remember { mutableStateOf(summary) }
    if (summary != null) shown = summary
    AnimatedVisibility(summary != null, modifier,
        enter = if (motion) fadeIn(PocketMotion.enter()) + slideInVertically(PocketMotion.enter()) { -it / 3 } else EnterTransition.None,
        exit = if (motion) fadeOut(PocketMotion.exit()) + slideOutVertically(PocketMotion.exit()) { -it / 3 } else ExitTransition.None,
        label = "conversation-recap") {
        val told = shown ?: return@AnimatedVisibility
        val c = Pocket.colors
        var paths by remember { mutableStateOf(false) }
        // Opaque, and it takes what touches it: a tap on it is not a tap on the row under it.
        PSurface(Modifier.fillMaxWidth().pointerInput(Unit) { }.testTag("conversation-recap"), shape = RoundedCornerShape(20.dp), color = c.surface,
            border = BorderStroke(.5.dp, c.line.copy(alpha = .7f))) {
            Column(Modifier.pocketResize().padding(start = 4.dp, end = 4.dp, top = 2.dp, bottom = 4.dp)) {
                Row(Modifier.padding(start = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                    PText("你离开的 ${recapAway(told.awayMillis)}", Modifier.weight(1f).testTag("conversation-recap-title"), style = Pocket.type.titleSmall, maxLines = 1,
                        overflow = TextOverflow.Ellipsis)
                    PIconButton(PocketIcons.Close, "关闭", onDismiss, Modifier.testTag("conversation-recap-dismiss"))
                }
                Column(Modifier.padding(horizontal = 12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (told.files.isNotEmpty()) {
                        Row(Modifier.clickable { paths = !paths }.testTag("conversation-recap-files"), verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                            PText("改了 ${told.files.size} 个文件", style = Pocket.type.bodySmall)
                            ActivityExpansionIcon(paths)
                        }
                        PExpand(paths) {
                            Column(Modifier.fillMaxWidth().heightIn(max = 132.dp).verticalScroll(rememberScrollState()).testTag("conversation-recap-paths"),
                                verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                told.files.forEach { path ->
                                    PText(path, style = Pocket.type.caption, color = c.inkMuted, maxLines = 1, overflow = TextOverflow.StartEllipsis, translate = false)
                                }
                            }
                        }
                    }
                    recapLines(told, waiting).forEach { line -> PText(line, style = Pocket.type.bodySmall) }
                }
                if (onJump != null) PTextAction("从这里看起", onJump, Modifier.testTag("conversation-recap-jump"), leading = PocketIcons.ArrowDownward)
                else Spacer(Modifier.height(10.dp))
            }
        }
    }
}
