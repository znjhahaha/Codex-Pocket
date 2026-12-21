package dev.codexpocket.app.ui.kit

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Shapes that behave like drops of one liquid. Things that are one piece of work are drawn as one body: two drops
 * near each other grow a neck and become one, a drop pulled away thins and lets go, a drop at work is never quite
 * round. Everything is added to a single path and wound the same way round, so bodies that overlap fill as one and
 * a translucent fill never shows where they meet.
 *
 * The joint is the metaball construction (two tangent curves between two circles), not a blur: it is exact at any
 * size, costs a few curves a frame and draws the same on every device.
 */
internal object Liquid {
    private const val Kappa = .5522848f
    private const val Tau = (2.0 * PI).toFloat()
    private const val Points = 16
    // Drawing is confined to the UI thread.
    private val xs = FloatArray(Points)
    private val ys = FloatArray(Points)

    /** A circle, wound the way every shape here is. */
    fun circle(path: Path, c: Offset, r: Float) {
        if (r <= 0f) return
        val k = r * Kappa
        path.moveTo(c.x + r, c.y)
        path.cubicTo(c.x + r, c.y + k, c.x + k, c.y + r, c.x, c.y + r)
        path.cubicTo(c.x - k, c.y + r, c.x - r, c.y + k, c.x - r, c.y)
        path.cubicTo(c.x - r, c.y - k, c.x - k, c.y - r, c.x, c.y - r)
        path.cubicTo(c.x + k, c.y - r, c.x + r, c.y - k, c.x + r, c.y)
        path.close()
    }

    /** A capsule: a box whose short sides are half circles. */
    fun capsule(path: Path, left: Float, top: Float, right: Float, bottom: Float) {
        val r = min(right - left, bottom - top) / 2f
        if (r <= 0f) return
        val k = r * Kappa
        path.moveTo(right, top + r)
        path.lineTo(right, bottom - r)
        path.cubicTo(right, bottom - r + k, right - r + k, bottom, right - r, bottom)
        path.lineTo(left + r, bottom)
        path.cubicTo(left + r - k, bottom, left, bottom - r + k, left, bottom - r)
        path.lineTo(left, top + r)
        path.cubicTo(left, top + r - k, left + r - k, top, left + r, top)
        path.lineTo(right - r, top)
        path.cubicTo(right - r + k, top, right, top + r - k, right, top + r)
        path.close()
    }

    /** How the edge of a drop at work stands out from round at angle [theta], in -1..1. It is where it began when [t] has gone from 0 to 1. */
    fun wave(theta: Float, t: Float, seed: Float): Float =
        .5f * sin(2f * theta + Tau * t + seed) + .32f * sin(3f * theta - 2f * Tau * t + seed * 1.7f) + .18f * sin(5f * theta + 3f * Tau * t + seed * .6f)

    /**
     * A drop about [c]: a circle of radius [r] whose edge moves in and out by [wobble] of the radius as [t] goes
     * from 0 to 1 and round again. With no wobble it is the circle.
     */
    fun blob(path: Path, c: Offset, r: Float, t: Float, wobble: Float, seed: Float = 0f) {
        if (r <= 0f) return
        if (wobble <= .001f) return circle(path, c, r)
        for (i in 0 until Points) {
            val theta = Tau * i / Points
            val reach = r * (1f + wobble * wave(theta, t, seed))
            xs[i] = c.x + reach * cos(theta); ys[i] = c.y + reach * sin(theta)
        }
        // A closed curve through the points (Catmull-Rom), which is as smooth where it closes as anywhere else.
        path.moveTo(xs[0], ys[0])
        for (i in 0 until Points) {
            val before = (i + Points - 1) % Points; val next = (i + 1) % Points; val after = (i + 2) % Points
            path.cubicTo(xs[i] + (xs[next] - xs[before]) / 6f, ys[i] + (ys[next] - ys[before]) / 6f,
                xs[next] - (xs[after] - xs[i]) / 6f, ys[next] - (ys[after] - ys[i]) / 6f, xs[next], ys[next])
        }
        path.close()
    }

    /**
     * The neck between two drops: nothing where they are further apart than [reach] times their radii, a thread as
     * they come within it, as wide as [spread] allows (0 none, .5 full) once they touch. True where there is one.
     * The drops themselves are added by the caller.
     */
    fun bridge(path: Path, a: Offset, ra: Float, b: Offset, rb: Float, spread: Float = .5f, reach: Float = 1.45f, handle: Float = 2.4f): Boolean {
        val dx = b.x - a.x; val dy = b.y - a.y
        val d = kotlin.math.sqrt(dx * dx + dy * dy)
        val touching = ra + rb
        val limit = touching * reach
        if (ra <= 0f || rb <= 0f || d >= limit || d <= abs(ra - rb)) return false
        // Between touching and letting go the neck thins to nothing, so it neither appears nor breaks at full width.
        val near = if (d <= touching || limit <= touching) 1f else ((limit - d) / (limit - touching)).let { it * it * (3f - 2f * it) }
        val v = spread.coerceIn(0f, .5f) * near
        if (v <= .004f) return false
        val u1 = if (d < touching) acos(((ra * ra + d * d - rb * rb) / (2f * ra * d)).coerceIn(-1f, 1f)) else 0f
        val u2 = if (d < touching) acos(((rb * rb + d * d - ra * ra) / (2f * rb * d)).coerceIn(-1f, 1f)) else 0f
        val between = atan2(dy, dx)
        val widest = acos(((ra - rb) / d).coerceIn(-1f, 1f))
        val pi = PI.toFloat()
        val a1 = between + u1 + (widest - u1) * v
        val a2 = between - u1 - (widest - u1) * v
        val a3 = between + pi - u2 - (pi - u2 - widest) * v
        val a4 = between - pi + u2 + (pi - u2 - widest) * v
        val p1x = a.x + ra * cos(a1); val p1y = a.y + ra * sin(a1)
        val p2x = a.x + ra * cos(a2); val p2y = a.y + ra * sin(a2)
        val p3x = b.x + rb * cos(a3); val p3y = b.y + rb * sin(a3)
        val p4x = b.x + rb * cos(a4); val p4y = b.y + rb * sin(a4)
        val span = kotlin.math.sqrt((p1x - p3x) * (p1x - p3x) + (p1y - p3y) * (p1y - p3y))
        val pull = min(v * handle, span / touching) * min(1f, d * 2f / touching)
        val ha = ra * pull; val hb = rb * pull
        val half = pi / 2f
        // From the first drop's upper edge over to the second, back along the lower: the same way round as the drops.
        path.moveTo(p2x, p2y)
        path.cubicTo(p2x + ha * cos(a2 + half), p2y + ha * sin(a2 + half), p4x + hb * cos(a4 - half), p4y + hb * sin(a4 - half), p4x, p4y)
        path.lineTo(p3x, p3y)
        path.cubicTo(p3x + hb * cos(a3 + half), p3y + hb * sin(a3 + half), p1x + ha * cos(a1 - half), p1y + ha * sin(a1 - half), p1x, p1y)
        path.close()
        return true
    }

    /**
     * A thumb that travels as a drop does: round at rest, and between [from] and [to] (the centres of its two ends)
     * two ends joined by a neck that thins the further it is drawn out, the ends a little smaller for what the neck holds.
     */
    fun thumb(path: Path, from: Offset, to: Offset, r: Float) {
        val dx = to.x - from.x; val dy = to.y - from.y
        val d = kotlin.math.sqrt(dx * dx + dy * dy)
        if (d < .5f) return circle(path, from, r)
        val drawn = (d / (r * 2.6f)).coerceIn(0f, 1f)
        val end = r * (1f - .2f * drawn)
        circle(path, from, end); circle(path, to, end)
        bridge(path, from, end, to, end, spread = .5f - .2f * drawn, reach = 64f)
    }
}

/** A ring that leaves a drop when something about it has happened: 0 as it leaves, 1 when it is gone. */
@Composable
private fun rememberRipple(trigger: Any?, motion: Boolean): Animatable<Float, *> {
    val ring = remember { Animatable(1f) }
    val first = remember { booleanArrayOf(true) }
    LaunchedEffect(trigger) {
        if (first[0]) { first[0] = false; return@LaunchedEffect }
        if (!motion) { ring.snapTo(1f); return@LaunchedEffect }
        ring.snapTo(0f)
        ring.animateTo(1f, tween(640, easing = PocketMotion.EaseOut))
    }
    return ring
}

/**
 * One drop, [size] across, with [content] in its middle. While [active] it is at work: its edge moves, never the
 * same twice in a row, and a fainter body in [halo] moves about it the other way. While [swell] it draws breath
 * slowly, for something that waits. A ring leaves it whenever [ripple] changes. With motion off it is a round well.
 */
@Composable
internal fun PLiquidDrop(modifier: Modifier = Modifier, size: Dp = 28.dp, fill: Color = Pocket.colors.fillStrong, halo: Color = Color.Unspecified, active: Boolean = false,
    swell: Boolean = false, ripple: Any? = null, seed: Int = 0, content: @Composable BoxScope.() -> Unit = {}) {
    val motion = rememberPocketMotion()
    val phase = rememberGlyphLoop(active || swell, LiquidPeriod)
    val level by animateFloatAsState(if (active && motion) 1f else 0f, PocketMotion.state<Float>().orSnap(motion), label = "liquid-drop-level")
    val breath by animateFloatAsState(if (swell && motion) 1f else 0f, PocketMotion.state<Float>().orSnap(motion), label = "liquid-drop-breath")
    val body by animateColorAsState(fill, PocketMotion.color<Color>().orSnap(motion), label = "liquid-drop-fill")
    val about by animateColorAsState(if (halo == Color.Unspecified) Color.Transparent else halo, PocketMotion.color<Color>().orSnap(motion), label = "liquid-drop-halo")
    val ring = rememberRipple(ripple, motion)
    val path = remember { Path() }
    Box(modifier.size(size).drawBehind {
        val r = this.size.minDimension / 2f
        val t = phase.value
        val work = level.coerceIn(0f, 1f)
        val drawn = r * (1f + .07f * breath * sin(4.0 * PI * t).toFloat())
        if (about.alpha > 0f && work > 0f) {
            path.rewind()
            Liquid.blob(path, center, drawn * (1f + .24f * work), 1f - t, .11f * work, seed * 1.3f + 2f)
            drawPath(path, about.copy(alpha = about.alpha * work))
        }
        path.rewind()
        Liquid.blob(path, center, drawn, t, .085f * work, seed.toFloat())
        drawPath(path, body)
        val gone = ring.value
        if (gone < 1f) drawCircle(body.copy(alpha = (1f - gone) * .7f), r * (1f + .85f * gone), center, style = Stroke(1.5.dp.toPx() * (1f - .5f * gone)))
    }, contentAlignment = Alignment.Center, content = content)
}

/** How long a drop at work takes to come round to the shape it began in. */
internal const val LiquidPeriod = 3200

/**
 * [count] drops in a row that are one body where they are near each other. [spread] says how far they stand out
 * from where they gather ([anchor]: 0 the first drop's place, 1 the last's): 1 is each in its own place, [step]
 * apart, and 0 is all of them in one, so that going from 0 to 1 is one drop becoming several and the way back is
 * several becoming one. Where [step] is less than [size] the drops overlap in their places and stay joined.
 * [active] drops are at work. [content] is what stands in each (a mark); it fades as its drop is taken up into
 * the one, all but the drop the others gather at. [spread] is read while drawing and placing, never composed.
 */
@Composable
internal fun PLiquidCluster(count: Int, modifier: Modifier = Modifier, size: Dp = 28.dp, step: Dp = 22.dp, spread: () -> Float = { 1f }, anchor: Float = 0f,
    fill: Color = Pocket.colors.fillStrong, active: (Int) -> Boolean = { false }, content: @Composable BoxScope.(Int) -> Unit = {}) {
    if (count <= 0) return
    val motion = rememberPocketMotion()
    val working = (0 until count).any(active)
    val phase = rememberGlyphLoop(working, LiquidPeriod)
    val levels = (0 until count).map { index ->
        key(index) { animateFloatAsState(if (active(index) && motion) 1f else 0f, PocketMotion.state<Float>().orSnap(motion), label = "liquid-cluster-level") }
    }
    val body by animateColorAsState(fill, PocketMotion.color<Color>().orSnap(motion), label = "liquid-cluster-fill")
    val path = remember { Path() }
    val home = ((count - 1) * anchor.coerceIn(0f, 1f)).roundToInt()
    Layout({
        repeat(count) { index ->
            Box(Modifier.size(size).graphicsLayer {
                val s = spread().coerceIn(0f, 1f)
                translationX = (home - index) * step.toPx() * (1f - s)
                // A drop taken up into the one has nothing of its own to show.
                alpha = if (index == home) 1f else ((s - .25f) / .5f).coerceIn(0f, 1f)
                val grown = if (index == home) 1f else .7f + .3f * s
                scaleX = grown; scaleY = grown
            }, contentAlignment = Alignment.Center) { content(index) }
        }
    }, modifier.drawBehind {
        val s = spread().coerceIn(0f, 1f)
        val r = size.toPx() / 2f
        val gap = step.toPx()
        val y = this.size.height / 2f
        val t = phase.value
        path.rewind()
        var last = Offset.Unspecified
        for (index in 0 until count) {
            val c = Offset(r + (home + (index - home) * s) * gap, y)
            Liquid.blob(path, c, r, t, .085f * levels[index].value.coerceIn(0f, 1f), index * 1.9f)
            if (index > 0) Liquid.bridge(path, last, r, c, r)
            last = c
        }
        drawPath(path, body)
    }) { measurables, constraints ->
        val side = size.roundToPx()
        val placed = measurables.map { it.measure(androidx.compose.ui.unit.Constraints.fixed(side, side)) }
        val width = side + (step.toPx() * (count - 1)).roundToInt()
        layout(width.coerceIn(constraints.minWidth, constraints.maxWidth.coerceAtLeast(constraints.minWidth)), side.coerceAtLeast(constraints.minHeight)) {
            placed.forEachIndexed { index, item -> item.place((index * step.toPx()).roundToInt(), 0) }
        }
    }
}

/**
 * The thumb of a [PSlideState] drawn as a drop: round over the item it rests on, drawn out between the item it is
 * leaving and the one it is going to while it travels. [item] is the width of one item, [y] where its middle lies.
 */
internal fun DrawScope.drawLiquidThumb(path: Path, slide: PSlideState, item: Float, radius: Float, color: Color, y: Float = size.height / 2f) {
    val from = Offset((slide.start.value + .5f) * item, y)
    val to = Offset((slide.end.value - .5f) * item, y)
    path.rewind()
    Liquid.thumb(path, from, to, radius * (1f + .06f * slide.lift.value))
    drawPath(path, color)
}
