package dev.codexpocket.app.ui

import androidx.compose.animation.core.withInfiniteAnimationFrameNanos
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import kotlin.math.min

/*
 * A member's line while it works: a soft thread in the agent's colour that fades as it runs down from the member's
 * drop, and a small drop of the same colour that slides down it, drawing a short tail, and melts into a ripple at the
 * foot before the next one leaves the drop. While the member waits for the reader the thread dims and a still ring
 * stands round the drop. A member at rest keeps only the quiet thread.
 */

/** How long a drop takes to run the line: one pace on any line, never hurried on a short one or slow on a long one. */
internal const val RailLegMin = .9f
internal const val RailLegMax = 2.4f
/** How long the drop takes to melt at the foot before the next leaves the drop. */
internal const val RailRest = .45f
/** Longer ago than anything here waits for, in seconds. */
internal const val RailAgo = 9f

/** How long a drop takes to run a line [span] px long: one pace on any line, within [RailLegMin] and [RailLegMax] seconds. */
internal fun railLeg(span: Float, density: Float): Float = (span / (150f * density)).coerceIn(RailLegMin, RailLegMax)

/** Eased progress along the line, 0 at the drop and 1 at the foot, slow to leave and slow to arrive. */
internal fun railEase(t: Float): Float { val v = t.coerceIn(0f, 1f); return v * v * (3f - 2f * v) }

/**
 * The drop on a member's line: how long ago its run began ([time], seconds), how far it is below the middle of the
 * member's drop ([at], px), and how long ago the last one reached the foot ([sinceArrive], seconds; [RailAgo] before any).
 */
internal data class RailState(val time: Float = 0f, val at: Float = 0f, val sinceArrive: Float = RailAgo)

/**
 * [s] moved on by [dt] seconds on a line [span] px long. The drop leaves the drop, runs down, stays at the foot for
 * [RailRest] seconds to melt, and the next one starts from the drop. A line that grows while the drop is at its foot
 * keeps it at the new foot.
 */
internal fun railStep(s: RailState, dt: Float, span: Float, density: Float): RailState {
    if (span <= 0f) return s
    val leg = railLeg(span, density)
    val time = s.time + dt
    val arrive = (s.sinceArrive + dt).coerceAtMost(RailAgo)
    return when {
        time < leg -> RailState(time, span * railEase(time / leg), arrive)
        time < leg + RailRest -> RailState(time, span, (time - leg).coerceAtMost(RailAgo))
        else -> RailState(0f, 0f, arrive)
    }
}

/** How far the ripple at the foot has spread, 0 to 1, [since] seconds after a drop arrived there; 0 once it is gone. */
internal fun railRipple(since: Float): Float = if (since >= RailRest + .15f) 0f else (since / (RailRest + .15f)).coerceIn(0f, 1f)

/** How far the ring about the drop has opened, 0 to 1, while a drop leaves it ([time] seconds since the run began). */
internal fun railLeave(time: Float): Float = (time / .5f).coerceIn(0f, 1f)

/** The drop on a member's line. The drawing writes [span] (how far the drop has to go now); each frame moves [state] on. */
internal class RailSignal {
    var span = 0f
    var state by mutableStateOf(RailState())
}

/** The drop on a member's line, moved on each frame while [active]. Each run starts from the member's drop. */
@Composable
internal fun rememberRailSignal(active: Boolean): RailSignal {
    val signal = remember { RailSignal() }
    val density = LocalDensity.current.density
    LaunchedEffect(active, density) {
        if (!active) return@LaunchedEffect
        signal.state = RailState()
        var last = -1L
        while (true) withInfiniteAnimationFrameNanos { now ->
            if (last >= 0) signal.state = railStep(signal.state, ((now - last) / 1e9f).coerceIn(0f, .05f), signal.span, density)
            last = now
        }
    }
    return signal
}

/**
 * A member's line, [top] to [bottom] at [x], under its drop at [head] (radius [drop]). While the member works
 * ([moving], 0 to 1) a drop of the agent's colour slides down the thread and melts into a ripple at its foot, and a
 * thin ring opens about the member's drop as each one leaves. While it waits for the reader ([halt], 0 to 1) a still
 * ring in [caution] stands round the drop and nothing runs.
 */
internal fun DrawScope.drawTeamRail(x: Float, head: Offset, drop: Float, top: Float, bottom: Float, tint: Color, caution: Color,
    moving: Float, halt: Float, signal: RailSignal) {
    val flowing = (moving * (1f - halt)).coerceIn(0f, 1f)
    if (bottom > top) {
        // The thread: strongest where it leaves the drop, fading as it runs down.
        val width = 2.dp.toPx()
        val from = (.30f + .16f * flowing).coerceAtMost(1f)
        val to = (.07f + .05f * flowing).coerceAtMost(1f)
        drawLine(Brush.verticalGradient(0f to tint.copy(alpha = from), 1f to tint.copy(alpha = to), startY = top, endY = bottom),
            Offset(x, top), Offset(x, bottom), width, StrokeCap.Round)
    }
    if (halt > 0f) drawCircle(caution.copy(alpha = .72f * halt), drop + 3.dp.toPx(), head, style = Stroke(1.3.dp.toPx()))
    val span = (bottom - head.y).coerceAtLeast(0f)
    signal.span = span
    if (flowing <= 0f || bottom - top < 24.dp.toPx()) return
    val s = signal.state
    val leg = railLeg(span, density)
    // The ripple the last drop left at the foot, opening and fading.
    val ripple = railRipple(s.sinceArrive)
    if (ripple > 0f && ripple < 1f) {
        val r = 2.dp.toPx() + 7.dp.toPx() * railEase(ripple)
        drawCircle(tint.copy(alpha = (1f - ripple) * .5f * flowing), r, Offset(x, bottom), style = Stroke(1.3.dp.toPx()))
    }
    // A thin ring opens about the drop as a drop leaves it.
    val leave = railLeave(s.time)
    if (s.time < .5f) drawCircle(tint.copy(alpha = (1f - leave) * .34f * flowing), drop + 3.dp.toPx() + 5.dp.toPx() * leave, head,
        style = Stroke(1.2.dp.toPx()))
    // The drop: it comes out of the thread as it leaves, and melts away at the foot.
    val fadeIn = (s.time / .14f).coerceIn(0f, 1f)
    val fadeOut = if (s.time > leg) 1f - ((s.time - leg) / RailRest).coerceIn(0f, 1f) else 1f
    val a = min(fadeIn, fadeOut) * flowing
    if (a <= 0f) return
    val y = head.y + s.at
    // Its tail: the thread behind it glows brighter the nearer it is to the drop.
    val tail = min(38.dp.toPx(), s.at)
    if (tail > 1f) drawLine(Brush.verticalGradient(0f to tint.copy(alpha = 0f), 1f to tint.copy(alpha = .55f * a),
        startY = y - tail, endY = y), Offset(x, y - tail), Offset(x, y), 2.2.dp.toPx(), StrokeCap.Round)
    // Its body: a soft halo about a bright core.
    drawCircle(tint.copy(alpha = .22f * a), 6.dp.toPx(), Offset(x, y))
    drawCircle(tint.copy(alpha = .95f * a), 2.2.dp.toPx(), Offset(x, y))
}
