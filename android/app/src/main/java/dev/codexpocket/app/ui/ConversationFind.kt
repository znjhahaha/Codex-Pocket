package dev.codexpocket.app.ui

import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.*
import dev.codexpocket.app.tr
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** How long a marked row keeps its tint before it fades. */
internal const val TranscriptMarkMillis = 900L
/** How long a message the phone holds may take to become a row at rest: rows are projected off the main thread and placed over a few frames. */
private const val JumpRowMillis = 3_000L

/**
 * The row a search or a find has brought the reader to, tinted for a moment so that it is seen among the others.
 * What it holds is read only while the rows are drawn: marking a row neither composes nor lays out the transcript.
 */
@Stable
internal class TranscriptMark {
    var row by mutableStateOf<String?>(null)
        private set
    /** Counts the marks, so the same row marked again is tinted again. */
    var serial by mutableIntStateOf(0)
        private set
    val level = Animatable(0f)
    fun show(key: String) { row = key; serial++ }
    internal fun clear() { row = null }
}

/** Plays [mark]: the tint comes in, stays [TranscriptMarkMillis] and fades. It has a scope of its own, so the page marked is not composed again for it. */
@Composable
internal fun TranscriptMarkEffect(mark: TranscriptMark) {
    val motion by rememberUpdatedState(rememberPocketMotion())
    LaunchedEffect(mark, mark.serial) {
        if (mark.row == null) return@LaunchedEffect
        mark.level.animateTo(1f, PocketMotion.enter<Float>().orSnap(motion))
        pocketPause(TranscriptMarkMillis)
        mark.level.animateTo(0f, PocketSprings.smooth<Float>(.6f).orSnap(motion))
        mark.clear()
    }
}

/** [mark]'s tint behind the row [key], a little wider than the row so that its words do not touch the edge. */
internal fun Modifier.transcriptMark(mark: TranscriptMark, key: String, tint: Color): Modifier = drawBehind {
    val level = if (mark.row == key) mark.level.value else 0f
    if (level <= 0f) return@drawBehind
    val bleed = 8.dp.toPx()
    drawRoundRect(tint, Offset(-bleed, -bleed / 2), Size(size.width + bleed * 2, size.height + bleed), CornerRadius(14.dp.toPx()), alpha = level.coerceIn(0f, 1f))
}

/** What looking for a searched message came to: the message's key, or none where the phone does not hold it. */
private class JumpLocated(val item: String?)

/**
 * Takes the reader to the message a search found, once the conversation it was found in is the one open and its
 * rows have been placed and have come to rest ([settled]): a conversation is still finding its own place until
 * then, and would take the reader back to it. One with nothing to show ([empty]) has no rows to wait for. The
 * message is looked for in what the phone holds and then in older pages; found, the row that shows it is gone to
 * ([onGo]), and where it is not, that is said. Either way the jump is then let go, and so is one whose page is left
 * before it was taken up: it would otherwise wait for the conversation's next opening. A jump for another
 * conversation is not this page's.
 */
@Composable
internal fun ConversationJumpEffect(repo: PocketRepository, chat: ThreadKey, settled: Boolean, empty: Boolean, rows: List<TranscriptRow>, onGo: (String) -> Unit) {
    val jump = repo.conversationJump.collectAsState().value?.takeIf { it.key == chat }
    val latestRows by rememberUpdatedState(rows)
    val atRest by rememberUpdatedState(settled)
    val ready = settled || empty
    val go by rememberUpdatedState(onGo)
    val context = LocalContext.current
    // Looking for the message waits on the repository and may come back on its thread: what it found is only handed
    // over here, and the page is moved by the effect below, which the composition starts on its own thread.
    var located by remember(jump) { mutableStateOf<JumpLocated?>(null) }
    LaunchedEffect(jump, ready) {
        if (jump == null || !ready) return@LaunchedEffect
        located = JumpLocated(repo.locateMessage(jump)?.key)
    }
    val found = located
    LaunchedEffect(jump, found) {
        if (jump == null || found == null) return@LaunchedEffect
        val row = found.item?.let { item -> withTimeoutOrNull(JumpRowMillis) { snapshotFlow { if (atRest) ConversationFinds.row(latestRows, item) else null }.first { it != null } } }
        if (row != null) go(row) else Toast.makeText(context, tr("没有找到这条消息"), Toast.LENGTH_SHORT).show()
        repo.consumeJump(jump)
    }
    DisposableEffect(jump) { onDispose { jump?.let(repo::consumeJump) } }
}

/**
 * A find in the open conversation, as its page and its menu share it: whether the bar is open, and the room it takes
 * over the head of the transcript. What is typed and found is read by the bar alone, never by the page.
 */
@Stable
internal class ConversationFindState {
    var open by mutableStateOf(false)
        private set
    /** Counts the openings: each one takes the field's focus. */
    var opened by mutableIntStateOf(0)
        private set
    /** The bar's height once it has come to rest, in pixels; 0 while it is closed. */
    var room by mutableIntStateOf(0)
        internal set
    internal var text by mutableStateOf("")
    /** What the conversation was last read through for and what was found, as the reading left it; null while nothing is looked for. */
    internal var read by mutableStateOf<FindRead?>(null)
    internal var result by mutableStateOf(FindResult())
    /** The reader asked to look further back: reading older pages and their end are said only then. */
    internal var asked by mutableStateOf(false)
    /** The opening whose field has taken the focus: a page come back to with its bar still open does not raise the keyboard again. */
    internal var focused = 0
    fun open() { if (!open) reset(); open = true; opened++ }
    fun close() { open = false; reset() }
    private fun reset() { text = ""; read = null; result = FindResult(); asked = false }
}

/** The messages that say [query], as one reading of the conversation found them. */
internal class FindRead(val query: String, val matches: List<FindMatch>)

/**
 * The room the open bar takes, to be added to the transcript's own top padding: with it a row gone to stands clear
 * of the bar, the first rows of the conversation included, which could not be brought out from under it otherwise.
 * As the bar comes and goes the rows are held where they are on screen (it lies over them), so nothing the reader
 * is reading moves. A page come back to with its bar open was left with that room already in it, and is put back
 * as it was.
 */
@Composable
internal fun rememberFindInset(find: ConversationFindState, list: LazyListState): Dp {
    val room = find.room
    val held = remember(list) { intArrayOf(room) }
    SideEffect {
        val by = room - held[0]
        if (by != 0) { held[0] = room; list.requestScrollToItem(list.firstVisibleItemIndex, list.firstVisibleItemScrollOffset + by) }
    }
    return with(LocalDensity.current) { room.toDp() }
}

/**
 * Finds words in the open conversation: a field, how many messages say them and which one the reader is at, the way
 * to the one before and after, and, where the phone has not read the whole conversation, the way to look further
 * back ([more], [reading], [exhausted], [onOlder]). The messages are those of [rows]; they are read through off the
 * main thread once typing has paused, and again as the rows change. [onGo] takes the reader to a row.
 */
@Composable
internal fun ConversationFindBar(find: ConversationFindState, rows: List<TranscriptRow>, keys: List<String>, list: LazyListState,
    more: Boolean, reading: Boolean, exhausted: Boolean, onOlder: () -> Unit, onGo: (String) -> Unit, modifier: Modifier = Modifier) {
    val latestRows by rememberUpdatedState(rows)
    val latestKeys by rememberUpdatedState(keys)
    val go by rememberUpdatedState(onGo)
    LaunchedEffect(find) {
        snapshotFlow { if (find.open) ConversationFinds.query(find.text) else null }.distinctUntilChanged().collectLatest { query ->
            if (query == null) { find.read = null; return@collectLatest }
            pocketPause(ConversationFinds.DEBOUNCE_MILLIS)
            // One reading at a time, always of the newest rows: a reply being written changes them many times a second.
            // It only hands over what it found: it may come back on the thread that did the reading.
            snapshotFlow { latestRows }.conflate().collect { now -> find.read = FindRead(query, withContext(Dispatchers.Default) { ConversationFinds.matches(now, query) }) }
        }
    }
    // What was found is taken up where the page is composed: where the list is, and going to a row, are asked on its own thread.
    val read = find.read
    LaunchedEffect(find, list, read) {
        val old = find.result
        val next = if (read == null) FindResult()
            else ConversationFinds.found(old, read.query, read.matches) { ConversationFinds.nearest(read.matches, latestKeys, list.firstVisibleItemIndex) }
        find.result = next
        if (ConversationFinds.moves(old, next, find.asked)) next.match?.let { go(it.row) }
    }
    val focus = remember { FocusRequester() }
    val focusManager = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    val inputActive by rememberUpdatedState(LocalPocketInputActive.current)
    LaunchedEffect(find, find.opened) {
        if (!find.open || find.focused == find.opened) return@LaunchedEffect
        // The menu it was opened from keeps the page's focus until it has left, and the page then takes its own back.
        snapshotFlow { inputActive() }.first { it }
        repeat(2) { withFrameNanos { } }
        find.focused = find.opened
        runCatching { focus.requestFocus() }
        keyboard?.show()
    }
    val close = { focusManager.clearFocus(); keyboard?.hide(); find.close() }
    val step = { forward: Boolean -> ConversationFinds.step(find.result, forward).let { next -> find.result = next; next.match?.let { go(it.row) } }; Unit }
    BackHandler(find.open) { close() }
    val query = ConversationFinds.query(find.text)
    val result = find.result
    val older = if (query == null) FindOlder.None else ConversationFinds.older(more, reading, exhausted, find.asked)
    // What the second line last said stays on it while it folds away.
    var said by remember { mutableStateOf(older) }
    if (older != FindOlder.None) said = older
    var head by remember { mutableIntStateOf(0) }
    var foot by remember { mutableIntStateOf(0) }
    val gap = with(LocalDensity.current) { 8.dp.roundToPx() }
    // The height it will have, not the one it is passing through: the transcript makes room once, not in every frame.
    // Until it has been measured it has the room it had: none when just opened, its own on a page come back to.
    val room = if (!find.open) 0 else if (head > 0) head + (if (older != FindOlder.None) foot else 0) + gap else find.room
    SideEffect { find.room = room }
    PExpand(find.open, modifier) {
        val c = Pocket.colors
        PSurface(Modifier.fillMaxWidth().testTag("conversation-find-bar")
            .onPreviewKeyEvent { if (it.key == Key.Escape && it.type == KeyEventType.KeyDown) { close(); true } else false },
            shape = RoundedCornerShape(20.dp), color = c.surface, border = BorderStroke(.5.dp, c.line.copy(alpha = .7f))) {
            Column {
                Row(Modifier.onSizeChanged { head = it.height }.padding(start = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                    val label = tr("在对话中查找")
                    PTextField(find.text, { find.text = it }, Modifier.weight(1f).focusRequester(focus).testTag("conversation-find-field")
                        .semantics { contentDescription = label }, placeholder = "在对话中查找", singleLine = true, bare = true,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search), keyboardActions = KeyboardActions(onSearch = { step(true) }))
                    val count = Modifier.padding(start = 8.dp).testTag("conversation-find-count")
                    // Until the conversation has been read through for what is typed now, the last count stands.
                    if (query != null && result.query.isNotEmpty()) {
                        if (result.matches.isEmpty()) PText("无结果", count.semantics { liveRegion = LiveRegionMode.Polite }, style = Pocket.type.labelSmall,
                            color = c.inkMuted, maxLines = 1)
                        else {
                            val spoken = tr("第 ${result.current + 1} 个，共 ${result.matches.size} 个")
                            PText("${result.current + 1}/${result.matches.size}", count.semantics { liveRegion = LiveRegionMode.Polite; contentDescription = spoken },
                                style = Pocket.type.labelSmall.copy(fontFeatureSettings = "tnum"), color = c.inkMuted, maxLines = 1, translate = false)
                        }
                    }
                    PIconButton(PocketIcons.ExpandLess, "上一个", { step(false) }, Modifier.testTag("conversation-find-previous"), enabled = result.matches.isNotEmpty())
                    PIconButton(PocketIcons.ExpandMore, "下一个", { step(true) }, Modifier.testTag("conversation-find-next"), enabled = result.matches.isNotEmpty())
                    PIconButton(PocketIcons.Close, "关闭", close, Modifier.testTag("conversation-find-close"))
                }
                PExpand(older != FindOlder.None) {
                    Row(Modifier.onSizeChanged { foot = it.height }.fillMaxWidth().padding(start = 4.dp, end = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                        if (said == FindOlder.Exhausted) PText("已查到最早的记录", Modifier.padding(start = 12.dp, top = 2.dp, bottom = 12.dp).testTag("conversation-find-exhausted"),
                            style = Pocket.type.labelSmall, color = c.inkMuted, maxLines = 1)
                        else PTextAction({ find.asked = true; onOlder() }, Modifier.testTag("conversation-find-older"), enabled = said == FindOlder.Offered, tint = c.inkMuted) {
                            if (said == FindOlder.Reading) PSpinner(Modifier.padding(end = 6.dp).size(14.dp).testTag("conversation-find-reading"), stroke = 1.6.dp, color = c.inkMuted)
                            else PIcon(PocketIcons.ArrowUpward, null, Modifier.padding(end = 6.dp).size(16.dp))
                            PText("继续向前查找", maxLines = 1)
                        }
                    }
                }
            }
        }
    }
}
