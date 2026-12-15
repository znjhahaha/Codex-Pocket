package dev.codexpocket.app.ui

import dev.codexpocket.app.ui.kit.*
import android.os.Build
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.dp
import com.kyant.backdrop.Backdrop
import com.kyant.backdrop.drawBackdrop
import com.kyant.backdrop.effects.blur
import com.kyant.backdrop.effects.lens

/** The thumb is one size wherever the transcript is: it marks a place, it does not measure the page. */
internal val MinimapThumbHeight = 72.dp

/**
 * A small pane of glass over the miniature. It samples only the miniature's ink layer, never itself or an empty
 * transcript gutter. At rest it lies almost flat: the ink under it is as straight as the ink beside it. Held, it is
 * seen to rise a little, as a low dome would: its shadow falls further, light catches its upper edge, its underside
 * darkens, and the ink bends gently near its rim. It does not grow longer: what it covers stays what it covered.
 */
@Composable
internal fun MinimapGlassThumb(backdrop: Backdrop, held: Boolean, visibility: Float, modifier: Modifier) {
    val preferences = rememberPocketGlassPreferences()
    val dark = Pocket.colors.bg.luminance() < .3f
    val optics = LocalPocketGlass.current && !preferences.highContrast && !preferences.batterySaver &&
        LocalView.current.isHardwareAccelerated && Build.VERSION.SDK_INT >= 31
    val motion = rememberPocketMotion()
    // Up at once, back down on the looser spring: the pane is seen to settle after the finger leaves.
    val press by animateFloatAsState(if (held) 1f else 0f,
        (if (held) PocketMotion.press<Float>() else PocketMotion.release()).orSnap(motion), label = "minimap-glass-grip")
    val shape = RoundedCornerShape(10.dp)
    val fallback = Pocket.colors.fillStrong
    val material = if (optics) Modifier.drawBackdrop(
        backdrop = backdrop, shape = { shape },
        effects = {
            // Thin strokes stay thin, so their bending is what shows.
            blur(.2.dp.toPx())
            if (Build.VERSION.SDK_INT >= 33) {
                val lift = press.coerceIn(0f, 1f)
                // A small bend: a low dome. Bent hard, the ink at the rim smears into bands and the pane reads as a tube.
                lens(
                    refractionHeight = minOf((3.5f + 3.5f * lift).dp.toPx(), size.minDimension * .3f),
                    refractionAmount = minOf((1.2f + 2.6f * lift).dp.toPx(), size.minDimension * .14f),
                    depthEffect = true, chromaticAberration = false)
            }
        }, highlight = { null }, shadow = { null }, innerShadow = { null },
        // A light tint only: the ink under the pane stays as dark as the ink beside it.
        onDrawSurface = { drawRect(Color.White.copy(alpha = if (dark) .07f else .10f)) },
    ) else Modifier.background(fallback, shape)
    Box(modifier.graphicsLayer {
        // Letting go, it dips a hair below its resting size before it settles.
        val lift = press.coerceIn(-.4f, 1.2f)
        val raised = lift.coerceAtLeast(0f)
        alpha = visibility.coerceIn(0f, 1f)
        // The same in both directions and small: a pane coming nearer, not one stretching.
        val near = 1f + lift * .035f
        scaleX = near; scaleY = near
        this.shape = shape
        shadowElevation = (1.5f + raised * 7.5f).dp.toPx()
        ambientShadowColor = Color.Black.copy(alpha = if (dark) .5f else .22f + raised * .28f)
        spotShadowColor = Color.Black.copy(alpha = if (dark) .7f else .30f + raised * .40f)
        clip = true
    }.then(material).drawWithContent {
        drawContent()
        val lift = press.coerceIn(0f, 1f)
        val inset = .5.dp.toPx()
        val rectSize = Size((size.width - 2 * inset).coerceAtLeast(0f), (size.height - 2 * inset).coerceAtLeast(0f))
        val radius = CornerRadius((minOf(10.dp.toPx(), size.minDimension / 2f) - inset).coerceAtLeast(0f))
        // A dome is lit from above and shaded underneath; both are faint at rest and plain when it is held.
        val light = (if (dark) .07f else .22f) * (.35f + .65f * lift)
        val shade = (if (dark) .26f else .11f) * (.4f + .6f * lift)
        drawRoundRect(Brush.verticalGradient(0f to Color.White.copy(alpha = light), .26f to Color.Transparent,
            .58f to Color.Transparent, 1f to Color.Black.copy(alpha = shade)), Offset(inset, inset), rectSize, radius)
        // The edge: a hairline all round, darker underneath, so the pane is told from a white page without an outline.
        val edge = if (dark) Color.White else Color.Black
        val line = if (dark) .16f + .06f * lift else .13f + .05f * lift
        drawRoundRect(Brush.verticalGradient(0f to edge.copy(alpha = line * .75f), 1f to edge.copy(alpha = line * (if (dark) .75f else 1.5f))),
            Offset(inset, inset), rectSize, radius, style = Stroke(.75.dp.toPx()))
        // Light caught along the upper edge, and a fainter return along the lower one, just inside the hairline.
        val rim = 1.3.dp.toPx()
        val glint = (if (dark) .30f else .95f) * (.45f + .55f * lift)
        drawRoundRect(Brush.verticalGradient(0f to Color.White.copy(alpha = glint), .22f to Color.Transparent,
            .86f to Color.Transparent, 1f to Color.White.copy(alpha = glint * .4f)),
            Offset(rim, rim), Size((size.width - 2 * rim).coerceAtLeast(0f), (size.height - 2 * rim).coerceAtLeast(0f)),
            CornerRadius((radius.x - rim + inset).coerceAtLeast(0f)), style = Stroke(1.dp.toPx()))
    })
}
