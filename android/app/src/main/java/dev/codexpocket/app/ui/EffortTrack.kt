package dev.codexpocket.app.ui

import dev.codexpocket.app.tr
import dev.codexpocket.app.data.PersistentEffort
import dev.codexpocket.app.ui.kit.*
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt
import kotlin.math.sin

/** A native catalog is discrete: dragging never invents an intermediate effort. */
internal fun effortTrackIndex(x: Float, width: Float, inset: Float, count: Int): Int =
    if (count <= 1 || width <= inset * 2) 0 else
        (((x - inset) / (width - inset * 2)).coerceIn(0f, 1f) * (count - 1)).roundToInt()

@Composable
internal fun EffortTrack(choices: List<String?>, selected: String?, known: Boolean, enabled: Boolean,
    label: String, onSelect: (String?) -> Unit) {
    if (choices.isEmpty()) return
    val index = choices.indexOf(selected).takeIf { known && it >= 0 }
    val persistent = index != null && selected == PersistentEffort
    val motion = rememberPocketMotion()
    val fraction by animateFloatAsState(when {
        index == null -> 0f
        choices.size == 1 -> if (persistent) 1f else 0f
        else -> index.toFloat() / choices.lastIndex
    }, PocketMotion.follow<Float>().orSnap(motion), label = "effort-thumb")
    val blend by animateFloatAsState(if (persistent) 1f else 0f,
        PocketMotion.color<Float>().orSnap(motion), label = "effort-persistent")
    val phase = rememberGlyphLoop(persistent && enabled, millis = 7200)
    val colors = Pocket.colors
    val sky = remember(colors) { Brush.horizontalGradient(listOf(colors.persistentNight, colors.persistentGlow, colors.persistentNight)) }
    val infinity = remember { Path().apply {
        moveTo(0f, 0f)
        cubicTo(4f, -5.5f, 9f, -5f, 9f, 0f)
        cubicTo(9f, 5f, 4f, 5.5f, 0f, 0f)
        cubicTo(-4f, -5.5f, -9f, -5f, -9f, 0f)
        cubicTo(-9f, 5f, -4f, 5.5f, 0f, 0f)
        close()
    } }
    val accent = effortAccent()
    val base = Pocket.colors.fillStrongest
    val dot = Pocket.colors.inkMuted.copy(alpha = .3f)
    val inset = with(LocalDensity.current) { 17.dp.toPx() }
    val callback by rememberUpdatedState(onSelect)
    val latestChoices by rememberUpdatedState(choices)
    var gestureIndex by remember { mutableIntStateOf(-1) }
    fun select(x: Float, width: Float) {
        val next = effortTrackIndex(x, width, inset, latestChoices.size)
        if (next != gestureIndex) { gestureIndex = next; callback(latestChoices[next]) }
    }
    Canvas(Modifier.fillMaxWidth().height(48.dp).testTag("effort-track")
        .semantics {
            contentDescription = tr("思考强度")
            stateDescription = tr(label)
            if (!enabled) disabled()
            progressBarRangeInfo = if (index == null) ProgressBarRangeInfo.Indeterminate
                else ProgressBarRangeInfo(index.toFloat(), 0f..choices.lastIndex.toFloat(), (choices.size - 2).coerceAtLeast(0))
            if (enabled) setProgress { value ->
                if (!value.isFinite()) false else { callback(choices[value.roundToInt().coerceIn(0, choices.lastIndex)]); true }
            }
        }
        .pointerInput(enabled, choices) {
            if (enabled) detectTapGestures(onTap = { gestureIndex = -1; select(it.x, size.width.toFloat()) })
        }
        .pointerInput(enabled, choices) {
            if (enabled) detectDragGestures(onDragStart = { gestureIndex = -1; select(it.x, size.width.toFloat()) }) { change, _ ->
                change.consume(); select(change.position.x, size.width.toFloat())
            }
        }) {
        val h = 32.dp.toPx()
        val top = (size.height - h) / 2
        val x = inset + (size.width - 2 * inset).coerceAtLeast(0f) * fraction.coerceIn(0f, 1f)
        val opacity = if (enabled) 1f else .4f
        drawRoundRect(base, Offset(0f, top), Size(size.width, h), CornerRadius(h / 2))
        if (index != null) {
            val fill = Size((x + inset).coerceAtMost(size.width), h)
            drawRoundRect(accent.copy(alpha = opacity * (1f - blend)), Offset(0f, top), fill, CornerRadius(h / 2))
            if (blend > 0f) {
                drawRoundRect(sky, Offset(0f, top), fill, CornerRadius(h / 2), alpha = opacity * blend)
                // Two bands drift along the rail. Fade each point at the ends to hide the wrap.
                val time = phase.value
                repeat(42) { i ->
                    val u = (i * .618034f + time * (1 + i % 2)) % 1f
                    val wave = sin(6.2831855f * (u + time + i * .037f))
                    val y = center.y + h * (.21f * wave + .25f * ((i * .4142f) % 1f - .5f))
                    val alpha = (minOf(u, 1f - u) * 14f).coerceIn(0f, 1f) * (.52f + wave * .23f)
                    drawCircle(Color.White.copy(alpha = opacity * blend * alpha), (.75f + i % 5 * .32f).dp.toPx(),
                        Offset(inset * .55f + u * (fill.width - inset * 1.1f), y))
                }
            }
        }
        choices.indices.forEach { i ->
            val cx = if (choices.size == 1) size.width / 2 else inset + (size.width - 2 * inset) * i / choices.lastIndex
            val marker = if (index != null && i <= index) Color.White.copy(alpha = .4f) else dot
            drawCircle(marker.copy(alpha = marker.alpha * (1f - blend)), 2.5.dp.toPx(), Offset(cx, size.height / 2))
        }
        if (index != null) {
            drawCircle(Color.Black.copy(alpha = .09f), 18.dp.toPx(), Offset(x, size.height / 2 + 1.dp.toPx()))
            drawCircle(Color.White, 16.5.dp.toPx(), Offset(x, size.height / 2))
            if (blend > 0f) translate(x, center.y) {
                scale(density * (.65f + .35f * blend), pivot = Offset.Zero) {
                    drawPath(infinity, PocketLightColors.persistentInk, alpha = blend * opacity, style = Stroke(1.7f))
                }
            }
        }
    }
}
