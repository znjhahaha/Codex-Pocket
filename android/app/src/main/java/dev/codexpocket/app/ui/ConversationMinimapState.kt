package dev.codexpocket.app.ui

import android.content.Context
import android.view.accessibility.AccessibilityManager
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.TranscriptRow
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged

internal const val MinimapIdleMillis = 2_500L
internal const val MinimapMotionMillis = 240
internal const val MinimapSeekIntervalMillis = 50L
/**
 * What a seek costs is the frames it holds up: its own layout, and the frames after it in which the rows that have
 * just appeared go on working (text is rendered off the main thread and laid out again when it is ready). Rows
 * never shown before can cost a third of a second. Measured on 2026-12-13 on MuMu in a conversation of several
 * hundred rows: seeking every 50 ms under a moving finger, as the rail used to, drew 10 frames in a 1.5 s drag, half
 * of them 350 ms late; the thumb stood still with the transcript.
 *
 * Under a moving finger a seek that costs little is made often, spaced so that seeking takes at most one part in
 * [MinimapSeekShare] of the time. One that costs more than [MinimapHeavySeekMillis] is not made while the finger
 * moves at all: the thumb is drawn in every frame, the place is named beside it, and the transcript is taken there
 * once the finger has rested for [MinimapSettleMillis] or has let go.
 */
internal const val MinimapSeekShare = 4L
internal const val MinimapHeavySeekMillis = 32L
internal const val MinimapSettleMillis = 90L
/** For this long after the finger lets go, the frames are still watched: what the last seek held up is known to the next touch. */
internal const val MinimapWatchAfterMillis = 400L
/** When the next seek under a moving finger is due, counted from the last one; null when it is not to be made while moving. */
internal fun minimapSeekSpacing(costMillis: Long): Long? =
    if (costMillis > MinimapHeavySeekMillis) null else maxOf(MinimapSeekIntervalMillis, costMillis.coerceAtLeast(0L) * MinimapSeekShare)
/**
 * What a frame adds to the strain: nothing when it came within two frame times of the one before (one dropped frame
 * is not a held-up transcript), otherwise what it was late by. A single stall is counted once and bounded.
 */
internal fun minimapFrameStrain(gapMillis: Long): Long = if (gapMillis <= 34L) 0L else (gapMillis - 17L).coerceAtMost(1_000L)

/** Share this instance with the host so its animated reservation and the rail stay identical. */
internal class ConversationMinimapState {
    var expanded by mutableStateOf(false)
        private set
    var held by mutableStateOf(false)
        internal set
    internal var previewKey by mutableStateOf<String?>(null)
    internal var previewFraction by mutableFloatStateOf(0f)
    internal var focused by mutableStateOf(false)
    internal var seeking by mutableStateOf(false)
    internal var seekKey by mutableStateOf<String?>(null)
    internal var navigationToken: Any? = null
    internal var interaction by mutableLongStateOf(0L)
    /** Where the thumb is while it is carried (px from the rail's top), NaN otherwise. Read while placing, not composing. */
    internal var dragTop by mutableFloatStateOf(Float.NaN)
    /**
     * Let go, the thumb travels from where the finger left it ([settleFrom], px) to where the transcript is: [settle]
     * is how much of that way is still to go, 1 at the moment of release and 0 at home. A share of the way, not a
     * distance, because the transcript may still be moving to its place while the thumb travels.
     */
    internal val settle = androidx.compose.animation.core.Animatable(0f)
    internal var settleFrom = Float.NaN
    /** What the last seek cost to lay out. Rows never seen before can take a third of a second each. */
    internal var seekCostMillis = 0L
    /** By how much the frames have come late since the last seek, summed: what that seek held up after its own layout. */
    internal var strainMillis = 0L
    internal var expansion: State<Float> = mutableFloatStateOf(0f)
    val reservedWidth: Dp get() = 24.dp + 24.dp * expansion.value
    val isInteracting: Boolean get() = held || previewKey != null || seeking

    fun expand() { expanded = true; touch() }
    fun collapse() { expanded = false; previewKey = null; touch() }
    internal fun touch() { interaction++ }
}

/**
 * What this reads while composing is read by the screen that holds the transcript: a composable that returns a value
 * has no scope of its own. So it reads only whether the rail is open. What the rail is doing from one frame to the
 * next (the place under the finger, a seek on its way) is read in [MinimapIdleCollapse], which has a scope of its own.
 * Measured 2026-12-13 on MuMu with simpleperf: with the named place read here, carrying the thumb recomposed the whole
 * chat screen, the composer and every row in view in every frame, and that was half of the main thread's time.
 */
@Composable
internal fun rememberConversationMinimapState(listState: LazyListState, scope: String = ""): ConversationMinimapState {
    val state = remember(listState, scope) { ConversationMinimapState() }
    val preferences = rememberPocketGlassPreferences()
    val motion = preferences.animatorsEnabled && !preferences.highContrast && !preferences.batterySaver
    state.expansion = animateFloatAsState(if (state.expanded) 1f else 0f,
        if (motion) tween(MinimapMotionMillis) else snap(), label = "conversation-minimap-width")
    MinimapIdleCollapse(state)
    return state
}

/** Shuts an open rail that has been left alone for [MinimapIdleMillis]. */
@Composable
private fun MinimapIdleCollapse(state: ConversationMinimapState) {
    val touchExploration = rememberMinimapTouchExploration()
    // Whether a place is named, not which: the name changes with every frame of a drag.
    val previewing by remember(state) { derivedStateOf { state.previewKey != null } }
    // Compose exposes input focus but no public virtual-node accessibility-focus observer.
    // During touch exploration keep an opened rail until explicit collapse, so TalkBack focus
    // cannot lose its node to a timeout. Keyboard focus is tracked by the rail itself.
    val focused = state.focused || touchExploration || state.seeking
    LaunchedEffect(state.expanded, state.held, previewing, focused, state.interaction) {
        if (minimapCanIdleCollapse(state.expanded, state.held, previewing, focused)) {
            val interaction = state.interaction
            delay(MinimapIdleMillis)
            if (interaction == state.interaction && minimapCanIdleCollapse(state.expanded,
                    state.held, state.previewKey != null, state.focused || touchExploration || state.seeking)) state.collapse()
        }
    }
}

@Composable
private fun rememberMinimapTouchExploration(): Boolean {
    val context = LocalContext.current
    val manager = remember(context) { context.getSystemService(Context.ACCESSIBILITY_SERVICE) as? AccessibilityManager }
    var enabled by remember(manager) { mutableStateOf(manager?.isTouchExplorationEnabled == true) }
    DisposableEffect(manager) {
        val listener = AccessibilityManager.TouchExplorationStateChangeListener { enabled = it }
        manager?.addTouchExplorationStateChangeListener(listener)
        onDispose { manager?.removeTouchExplorationStateChangeListener(listener) }
    }
    return enabled
}

internal fun minimapCanIdleCollapse(expanded: Boolean, held: Boolean, preview: Boolean, focused: Boolean) =
    expanded && !held && !preview && !focused

/** One trailing request, no timer/loop while idle. A release may bypass the cadence once. */
internal class MinimapSeekCoalescer {
    private var pending: MinimapTarget? = null
    private var last: MinimapTarget? = null
    private var nextAt = Long.MIN_VALUE
    fun offer(target: MinimapTarget, now: Long, flush: Boolean = false): MinimapTarget? {
        // Flush changes the cadence, not the destination. Reapplying an already
        // completed fractional seek can shift text after a row finishes measuring.
        // Cancelled seeks and preview-to-hidden expansion explicitly abandon last.
        pending = target.takeUnless { it == last }
        return take(now, flush)
    }
    fun waitMillis(now: Long): Long = if (pending == null || nextAt <= now) 0 else nextAt - now
    fun take(now: Long, flush: Boolean = false): MinimapTarget? {
        if (!flush && now < nextAt) return null
        val target = pending ?: return null
        pending = null
        last = target
        nextAt = now + MinimapSeekIntervalMillis
        return target
    }
    fun cancel() { pending = null; last = null }
    fun abandon(target: MinimapTarget) { if (last == target) last = null }
}

internal class MinimapVisibilityLatch {
    private var identity: String? = null
    private var visible = false
    fun update(conversationKey: String, loadedViewportHeights: Float): Boolean {
        if (identity != conversationKey) { identity = conversationKey; visible = false }
        if (loadedViewportHeights.isFinite() && loadedViewportHeights >= 1.5f) visible = true
        return visible
    }
}

/** Latches at 1.5 viewport heights, including a single tall loaded row; folding never flickers it. */
@Composable
internal fun rememberConversationMinimapVisibility(conversationKey: String, rows: List<TranscriptRow>,
    listState: LazyListState): Boolean {
    val latch = remember(conversationKey, listState) { MinimapVisibilityLatch() }
    var visible by remember(conversationKey, listState) { mutableStateOf(false) }
    val rowKeys by rememberUpdatedState(remember(rows) { rows.map { it.key }.toSet() })
    LaunchedEffect(conversationKey, listState) {
        snapshotFlow {
            val info = listState.layoutInfo
            val viewHeight = info.viewportEndOffset - info.afterContentPadding - maxOf(0, info.viewportStartOffset)
            val measured = info.visibleItemsInfo.filter { it.key in rowKeys && it.size > 0 }
            if (viewHeight <= 0 || measured.isEmpty()) 0f
            else (measured.sumOf { it.size.toDouble() } / measured.size * rowKeys.size / viewHeight).toFloat()
        }.distinctUntilChanged().collect { visible = latch.update(conversationKey, it) }
    }
    return visible && rows.isNotEmpty()
}
