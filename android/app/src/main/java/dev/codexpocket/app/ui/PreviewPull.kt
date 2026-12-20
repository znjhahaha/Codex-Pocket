package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitHorizontalTouchSlopOrCancellation
import androidx.compose.foundation.gestures.horizontalDrag
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.data.PreviewOffer
import dev.codexpocket.app.data.PreviewOffers
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/** What the tab says when it comes out of the edge by itself. */
internal enum class PreviewHint {
    /** A terminal's page answered. */
    Serving,
    /** A page whoever answers the conversation wrote the address of answered. */
    Mentioned,
    /** A turn that changed files is over. */
    Changed,
    /** The reader tapped the grip on the edge. */
    Asked;
    /** [agent] is whoever answers the conversation: Codex, or the other agent by its name. */
    fun words(agent: String) = when (this) {
        Serving -> "页面已就绪，左滑打开"
        Mentioned -> "$agent 起的页面，左滑打开"
        Changed -> "改完了，左滑看看"
        Asked -> "左滑或点一下打开"
    }
}

/**
 * A page the conversation's computer is serving is one swipe to the left away. The swipe draws a tab out of the right
 * edge; it follows the finger, says when letting go will open the page, and goes back in when let go short of that.
 * The page itself then arrives from the same edge, the way every page of the app does. The tab also comes out by
 * itself ([hint]) when there is something to say: a swipe nobody knows of opens nothing.
 */
internal class PreviewPull(private val scope: CoroutineScope) {
    /** How far a finger has drawn the tab out of the edge, in pixels. */
    val drawn = Animatable(0f)
    /** How much of what it says it shows by itself, 0 to 1 of [reach]. */
    val out = Animatable(0f)
    private val beckoning = Animatable(0f)
    /** How wide what the tab says is, in pixels: as far as it comes out by itself. */
    var reach by mutableFloatStateOf(0f)
    /** How far it leans out and back to say which way to go. */
    var beckon = 0f
    /** Let go now, the page opens. */
    var armed by mutableStateOf(false)
        private set
    /** A finger is drawing it. */
    var held by mutableStateOf(false)
        private set
    /** How far down the transcript the finger is: the tab comes out beside it. Negative: its own place on the edge. */
    var at by mutableFloatStateOf(-1f)
        private set
    /** Why it is out by itself; kept while it goes back in, so it does not change what it says on the way. */
    var hint by mutableStateOf<PreviewHint?>(null)
        private set
    // How far out it already was when the finger took it.
    private var base = 0f
    private var job: Job? = null

    /** How far out of the edge the tab is right now, whoever put it there. Read while drawing. */
    val shown: Float get() = maxOf(drawn.value, out.value * reach + beckoning.value)

    /** A finger takes it, [y] down the transcript, or where it stands (null: the finger is on the tab's own edge). */
    fun begin(y: Float?) {
        job?.cancel()
        base = shown.coerceAtLeast(0f)
        if (y != null && out.value == 0f) at = y
        held = true; armed = false
        val from = base
        scope.launch { drawn.snapTo(from); out.snapTo(0f); beckoning.snapTo(0f) }
    }

    /**
     * [pulled] is how far left the finger has gone. The tab keeps up with it as far as [arm], and gives only a little
     * beyond. A tab that was already out opens [least] further on, never at a mark it had passed by itself.
     */
    fun move(pulled: Float, arm: Float, give: Float, least: Float = 0f): Boolean {
        val mark = maxOf(arm, base + least)
        val total = base + pulled
        val changed = (total >= mark) != armed
        armed = total >= mark
        val to = if (total <= mark) total else mark + rubberBand(total - mark, give)
        scope.launch { drawn.snapTo(to) }
        return changed
    }

    /** Let go: the tab goes back into the edge, at once if the page is on its way over it. */
    fun release(opened: Boolean, motion: Boolean) {
        held = false; base = 0f
        job = scope.launch {
            if (opened && motion) pocketPause(260)
            armed = false
            if (opened || !motion) drawn.snapTo(0f) else drawn.animateTo(0f, PocketMotion.rebound())
            hint = null
        }
    }

    /**
     * The tab comes out by itself as far as what it says, leans the way a finger would take it, waits [hold]
     * milliseconds to be taken or tapped, and goes back in. A finger on it takes over where it stands.
     */
    fun hint(kind: PreviewHint, motion: Boolean, hold: Long = Hold) {
        if (held) return
        job?.cancel()
        job = scope.launch {
            if (drawn.value != 0f) { if (motion) drawn.animateTo(0f, PocketMotion.rebound()) else drawn.snapTo(0f) }
            beckoning.snapTo(0f)
            armed = false; at = -1f; hint = kind
            // What it says is measured before it moves: how far it comes out is how long that is.
            withFrameNanos { }
            if (motion) out.animateTo(1f, PocketSprings.snappy(.46f)) else out.snapTo(1f)
            if (motion && beckon > 0f) repeat(2) {
                pocketPause(520)
                beckoning.animateTo(beckon, PocketSprings.snappy(.26f))
                beckoning.animateTo(0f, PocketMotion.rebound())
            }
            pocketPause(hold)
            if (motion) out.animateTo(0f, PocketSprings.smooth(.4f)) else out.snapTo(0f)
            hint = null
        }
    }

    /** What it came out to say no longer holds (the page is open, or gone): it goes back in. */
    fun dismiss(motion: Boolean) {
        if (held || hint == null) return
        job?.cancel()
        job = scope.launch {
            beckoning.snapTo(0f)
            if (motion) out.animateTo(0f, PocketSprings.smooth(.3f)) else out.snapTo(0f)
            hint = null
        }
    }

    /** Tapped while it was out: the page is on its way over it. */
    fun taken(motion: Boolean) {
        job?.cancel()
        job = scope.launch {
            if (motion) pocketPause(260)
            out.snapTo(0f); beckoning.snapTo(0f)
            hint = null
        }
    }

    companion object {
        /** Past this the page opens when the finger lifts. */
        val Arm: Dp = 132.dp
        /** How much further the tab can be drawn against its own resistance. */
        val Give: Dp = 48.dp
        /** A tab already out opens this much further on. */
        val Least: Dp = 36.dp
        val Width: Dp = 300.dp
        /** The grip on the edge, and the room a finger has to find it. */
        val Grip: Dp = 14.dp
        val Edge: Dp = 26.dp
        val Height: Dp = 56.dp
        val Beckon: Dp = 9.dp
        /** How long it stays out by itself once it has said its piece. */
        const val Hold = 3_200L
    }
}

@Composable
internal fun rememberPreviewPull(): PreviewPull {
    val scope = rememberCoroutineScope()
    val beckon = with(LocalDensity.current) { PreviewPull.Beckon.toPx() }
    return remember { PreviewPull(scope) }.also { it.beckon = beckon }
}

/**
 * Put on the transcript, ahead of its own scrolling. A drag to the left that nothing inside claimed (a code block or a
 * table scrolling sideways comes first) draws the tab; a drag to the right is left alone for the back gesture.
 * [beside] is false on the tab's own edge: there the tab stays where it is instead of coming to the finger.
 */
internal fun Modifier.previewPull(pull: PreviewPull, enabled: Boolean, beside: Boolean = true, onOpen: () -> Unit): Modifier = composed {
    val open by rememberUpdatedState(onOpen)
    val haptics by rememberUpdatedState(rememberPocketHaptics())
    val motion by rememberUpdatedState(rememberPocketMotion())
    if (!enabled) return@composed this
    pointerInput(pull, beside) {
        val arm = PreviewPull.Arm.toPx()
        val give = PreviewPull.Give.toPx()
        val least = PreviewPull.Least.toPx()
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false)
            var pulled = 0f
            // The finger's own travel, not where it is on what it touches: the tab's edge changes size under it.
            var travel = 0f
            val velocity = VelocityTracker()
            velocity.addPosition(down.uptimeMillis, Offset.Zero)
            val first = awaitHorizontalTouchSlopOrCancellation(down.id) { change, over ->
                if (over < 0f) { change.consume(); pulled = -over; travel = over; velocity.addPosition(change.uptimeMillis, Offset(travel, 0f)) }
            } ?: return@awaitEachGesture
            pull.begin(if (beside) down.position.y else null)
            pull.move(pulled, arm, give, least)
            val lifted = horizontalDrag(first.id) { change ->
                val moved = change.positionChange().x
                pulled = (pulled - moved).coerceAtLeast(0f)
                travel += moved
                velocity.addPosition(change.uptimeMillis, Offset(travel, 0f))
                change.consume()
                // The finger feels the point past which letting go opens the page, and the way back.
                if (pull.move(pulled, arm, give, least)) haptics.perform(if (pull.armed) PocketHaptic.Threshold else PocketHaptic.Tick)
            }
            // A quick flick opens it however short it was.
            val flung = velocity.calculateVelocity().x < -900.dp.toPx() && pulled > 24.dp.toPx()
            val opened = lifted && (pull.armed || flung)
            if (opened) open()
            pull.release(opened, motion)
        }
    }
}

/**
 * What the edge offers, and the tab saying so when it has reason to. The page is a running terminal's ([served]),
 * else one Codex [mentioned] that the computer says is there, else the one [last] looked at. A page is pointed out
 * once per conversation, and only after [serves] has answered for it: a command line with a port in it is not yet a
 * page. [changed] is the turn that last ended having changed files; then the page is worth another look. Nothing is
 * said while a finger is on the transcript ([busy]) or something lies over it ([away]); what was being said is taken
 * back when something comes to lie over it.
 */
@Composable
internal fun rememberPreviewOffer(pull: PreviewPull, conversation: String, enabled: Boolean, served: Int?, mentioned: List<Int>, last: Int?,
    changed: String?, busy: Boolean, away: Boolean, serves: suspend (Int) -> Boolean): PreviewOffer? {
    var found by rememberSaveable(conversation) { mutableStateOf<Int?>(null) }
    var told by rememberSaveable(conversation) { mutableStateOf(IntArray(0)) }
    val motion by rememberUpdatedState(rememberPocketMotion())
    val waiting by rememberUpdatedState(busy || away)
    val ask by rememberUpdatedState(serves)
    val offer = if (enabled) PreviewOffers.offer(served, mentioned, found, last) else null
    val offered by rememberUpdatedState(offer)
    val candidate = if (enabled) PreviewOffers.candidate(served, mentioned) else null
    val running = served != null
    LaunchedEffect(conversation, candidate, running) {
        val port = candidate ?: return@LaunchedEffect
        if (port in told && (running || found == port)) return@LaunchedEffect
        var there = false
        for (wait in PreviewOffers.PROBES) { pocketPause(wait); if (ask(port)) { there = true; break } }
        if (!there) return@LaunchedEffect
        if (!running) found = port
        if (port in told) return@LaunchedEffect
        snapshotFlow { waiting }.first { !it }
        pocketPause(300)
        told += port
        pull.hint(if (running) PreviewHint.Serving else PreviewHint.Mentioned, motion)
    }
    LaunchedEffect(conversation, changed) {
        if (changed == null || waiting) return@LaunchedEffect
        val port = offered?.port ?: return@LaunchedEffect
        pocketPause(600)
        if (ask(port) && !waiting && offered?.port == port) pull.hint(PreviewHint.Changed, motion)
    }
    LaunchedEffect(away, offer == null) { if (away || offer == null) pull.dismiss(motion) }
    return offer
}

/**
 * The tab itself, and at rest a grip on the edge that says something can be drawn out of it. [port] is the page a
 * swipe would open; with none there is nothing on the edge at all. [room] is how tall the transcript is, [top] and
 * [bottom] what its bars cover. The grip tapped brings the tab out to say how; the tab tapped while it is out by
 * itself opens the page, and a finger on either draws it like a swipe on the transcript. [enabled] is false while the
 * page is open.
 */
@Composable
internal fun BoxScope.PreviewPullTab(pull: PreviewPull, port: Int?, room: Dp, top: Dp, bottom: Dp, enabled: Boolean = true, onOpen: () -> Unit = {}) {
    val c = Pocket.colors
    val motion = rememberPocketMotion()
    val density = LocalDensity.current
    val open by rememberUpdatedState(onOpen)
    // What it last named stays on it while it leaves.
    var named by remember { mutableIntStateOf(port ?: 0) }
    if (port != null) named = port
    val source = remember { MutableInteractionSource() }
    val standing = pull.hint != null && !pull.held
    AnimatedVisibility(port != null && enabled, Modifier.align(Alignment.TopEnd).graphicsLayer {
        translationY = pullMiddle(size.height, room.toPx(), top.toPx(), bottom.toPx())
    }, enter = if (motion) fadeIn(tween(240)) else fadeIn(tween(0)), exit = if (motion) fadeOut(tween(160)) else fadeOut(tween(0))) {
        // The finger's room on the edge: the grip at rest, all of the tab while it is out by itself.
        Box(Modifier.width(if (standing && pull.reach > 0f) with(density) { pull.reach.toDp() } else PreviewPull.Edge).height(PreviewPull.Height)
            .previewPull(pull, true, beside = false) { open() }
            .clickable(source, LocalIndication.current, role = Role.Button, onClickLabel = tr("打开预览")) {
                if (pull.hint != null) { open(); pull.taken(motion) } else pull.hint(PreviewHint.Asked, motion)
            }
            .semantics { contentDescription = tr("预览 localhost:$named，向左滑或点一下打开") }.testTag("preview-pull-edge"), contentAlignment = Alignment.CenterEnd) {
            val shape = RoundedCornerShape(topStart = 12.dp, bottomStart = 12.dp)
            Box(Modifier.graphicsLayer { alpha = (1f - pull.shown / 24.dp.toPx()).coerceIn(0f, 1f) }.size(PreviewPull.Grip, 44.dp)
                .shadow(3.dp, shape, clip = false).clip(shape).background(c.surface).border(.5.dp, c.line.copy(alpha = .5f), shape)
                .testTag("preview-pull-grip"), contentAlignment = Alignment.Center) {
                PIcon(PocketIcons.ChevronLeft, null, Modifier.size(12.dp), tint = c.inkMuted)
            }
        }
    }
    val hidden by remember { derivedStateOf { pull.shown <= 0f && pull.hint == null && !pull.held } }
    if (port == null && hidden) return
    val pressed by source.collectIsPressedAsState()
    val press by animateFloatAsState(if (pressed && standing) .95f else 1f, PocketSprings.snappy<Float>().orSnap(motion), label = "pull-press")
    val ground by animateColorAsState(if (pull.armed) c.solid else c.surface, PocketMotion.color<Color>().orSnap(motion), label = "pull-ground")
    val ink by animateColorAsState(if (pull.armed) c.onSolid else c.ink, PocketMotion.color<Color>().orSnap(motion), label = "pull-ink")
    val soft by animateColorAsState(if (pull.armed) c.onSolid.copy(alpha = .72f) else c.inkMuted, PocketMotion.color<Color>().orSnap(motion), label = "pull-soft")
    val shape = RoundedCornerShape(topStart = 24.dp, bottomStart = 24.dp)
    Box(Modifier.align(Alignment.TopEnd).width(PreviewPull.Width).graphicsLayer {
        val shown = pull.shown.coerceAtLeast(0f)
        // It is as wide as it can ever be drawn, so its far end is always off the screen: it reads as part of the edge.
        translationX = size.width - shown
        val low = top.toPx()
        val high = (room.toPx() - bottom.toPx() - size.height).coerceAtLeast(low)
        translationY = if (pull.at < 0f) pullMiddle(size.height, room.toPx(), low, bottom.toPx()) else (pull.at - size.height / 2f).coerceIn(low, high)
        alpha = (shown / 10.dp.toPx()).coerceIn(0f, 1f)
        scaleX = press; scaleY = press; transformOrigin = TransformOrigin(0f, .5f)
    }.shadow(12.dp, shape, clip = false).clip(shape).background(ground).testTag("preview-pull").clearAndSetSemantics { }) {
        Row(Modifier.onSizeChanged { pull.reach = it.width.toFloat() }.heightIn(min = 52.dp).padding(start = 12.dp, end = 16.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
            Box(Modifier.size(30.dp).pocketBounce(pull.armed, depth = .22f).clip(CircleShape).background(if (pull.armed) c.onSolid.copy(alpha = .16f) else c.sunken),
                contentAlignment = Alignment.Center) {
                PSwap(pull.armed, Modifier.size(18.dp), blur = 3.dp, scale = .6f, label = "pull-mark") { ready ->
                    PIcon(if (ready) PocketIcons.ArrowBack else PocketIcons.Globe, null, Modifier.size(17.dp), tint = ink)
                }
            }
            Column {
                PText("预览 :$named", style = Pocket.type.label.copy(fontFeatureSettings = "tnum"), color = ink, maxLines = 1)
                // Under a finger it says what the finger is doing; by itself, why it came out.
                val words = when { pull.armed -> "松手打开"; pull.held -> "继续左滑"; else -> pull.hint?.words(conversationAgent) ?: "继续左滑" }
                PSwapText(words, style = Pocket.type.caption, color = soft)
            }
        }
    }
}

/** Where on the edge the tab and its grip stand: the middle of what the bars leave of the transcript, whatever their own height. */
private fun pullMiddle(height: Float, room: Float, top: Float, bottom: Float): Float = (top + (room - bottom - height).coerceAtLeast(top)) / 2f
