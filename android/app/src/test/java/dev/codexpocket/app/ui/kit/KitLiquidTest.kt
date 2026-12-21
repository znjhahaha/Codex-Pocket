package dev.codexpocket.app.ui.kit

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.ui.LocalPocketGlass
import dev.codexpocket.app.ui.LocalPocketGlassPreferences
import dev.codexpocket.app.ui.PocketGlassPreferences
import dev.codexpocket.app.ui.PocketTheme
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The liquid shapes: two drops grow a neck as they near and are one body where they touch, a drop at work is back in
 * the shape it began in when its pass is over, a cluster is one drop that parts into several, and a sliding thumb is
 * drawn out between the item it leaves and the one it goes to. With motion off all of them are still.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w360dp-h800dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class KitLiquidTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private lateinit var view: android.view.View
    private var preferences by mutableStateOf(PocketGlassPreferences(false, false, true))
    private val ink = Color(0xFF1144AA)

    private fun content(block: @Composable () -> Unit) {
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            view = LocalView.current
            CompositionLocalProvider(LocalPocketGlassPreferences provides preferences, LocalPocketGlass provides false) { block() }
        } } }
        compose.waitForIdle()
    }
    /** The pixels of [tag], row after row, and how wide it is. */
    private fun region(tag: String): Pair<IntArray, Int> {
        val b = compose.onNodeWithTag(tag, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        return compose.runOnIdle {
            val bitmap = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            val width = b.right.toInt() - b.left.toInt(); val height = b.bottom.toInt() - b.top.toInt()
            IntArray(width * height).also { bitmap.getPixels(it, 0, width, b.left.toInt(), b.top.toInt(), width, height); bitmap.recycle() } to width
        }
    }
    /** The first and last column of [tag] that holds any of the test's ink, or null where there is none. */
    private fun span(tag: String): IntRange? {
        val (pixels, width) = region(tag)
        val columns = pixels.indices.filter { pixels[it] == ink.toArgb() }.map { it % width }
        return if (columns.isEmpty()) null else columns.min()..columns.max()
    }
    private fun frames(count: Int) = repeat(count) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
    private fun differing(a: IntArray, b: IntArray) = a.indices.count { a[it] != b[it] }

    @Test fun twoDropsGrowANeckAsTheyNearAndTheShapesAreExact() {
        fun neck(distance: Float): Path? = Path().takeIf { Liquid.bridge(it, Offset(0f, 0f), 10f, Offset(distance, 0f), 10f) }
        assertNull("far apart they are two drops", neck(40f)); assertNull(neck(29.5f))
        val thread = neck(27f)!!; val joined = neck(20f)!!; val merged = neck(12f)!!
        // The neck lies between the two, never outside them, and is wider the nearer they are.
        listOf(thread, joined, merged).forEach { path ->
            val box = path.getBounds()
            assertTrue("$box", box.left >= -10f && box.right <= 37f && box.top >= -10.01f && box.bottom <= 10.01f)
        }
        assertTrue(thread.getBounds().height < joined.getBounds().height)
        assertNull("one inside the other has nothing to join", Path().takeIf { Liquid.bridge(it, Offset(0f, 0f), 10f, Offset(1f, 0f), 3f) })
        assertNull(Path().takeIf { Liquid.bridge(it, Offset(0f, 0f), 10f, Offset(20f, 0f), 10f, spread = 0f) })

        // A drop at rest is a circle; at work its edge stays within what it may move by, and a pass ends on the shape it began with.
        val round = Path().also { Liquid.blob(it, Offset(50f, 50f), 20f, .3f, 0f) }.getBounds()
        assertEquals(30f, round.left, .01f); assertEquals(70f, round.right, .01f); assertEquals(30f, round.top, .01f); assertEquals(70f, round.bottom, .01f)
        fun at(t: Float) = Path().also { Liquid.blob(it, Offset(50f, 50f), 20f, t, .1f, 1.3f) }.getBounds()
        val begun = at(0f); val middle = at(.4f); val ended = at(1f)
        assertNotEquals(begun, middle)
        assertEquals(begun.left, ended.left, .01f); assertEquals(begun.right, ended.right, .01f); assertEquals(begun.top, ended.top, .01f); assertEquals(begun.bottom, ended.bottom, .01f)
        listOf(begun, middle).forEach { box -> assertTrue("$box", box.left > 27f && box.right < 73f && box.top > 27f && box.bottom < 73f && box.width > 36f) }
        for (i in 0 until 24) assertEquals(Liquid.wave(i * .26f, 0f, .7f), Liquid.wave(i * .26f, 1f, .7f), .0001f)

        // A thumb at rest is round; on its way it reaches from where it leaves to where it goes, with smaller ends.
        val rest = Path().also { Liquid.thumb(it, Offset(30f, 20f), Offset(30f, 20f), 12f) }.getBounds()
        assertEquals(24f, rest.width, .01f); assertEquals(24f, rest.height, .01f)
        val drawn = Path().also { Liquid.thumb(it, Offset(30f, 20f), Offset(90f, 20f), 12f) }.getBounds()
        assertTrue("$drawn", drawn.left < 21f && drawn.right > 99f && drawn.height < 24f && drawn.height > 18f)
        // A capsule is as wide and as tall as it was asked to be.
        val capsule = Path().also { Liquid.capsule(it, 4f, 6f, 64f, 26f) }.getBounds()
        assertEquals(4f, capsule.left, .01f); assertEquals(64f, capsule.right, .01f); assertEquals(6f, capsule.top, .01f); assertEquals(26f, capsule.bottom, .01f)
    }

    @Test fun aDropMovesOnlyWhileItIsAtWorkAndIsRoundAgainAfterwards() {
        compose.mainClock.autoAdvance = false
        var active by mutableStateOf(false)
        content { Box(Modifier.size(80.dp).testTag("drop"), contentAlignment = androidx.compose.ui.Alignment.Center) { PLiquidDrop(size = 40.dp, fill = ink, halo = ink.copy(alpha = .3f), active = active) } }
        frames(4)
        val rest = region("drop").first
        assertTrue("the drop is drawn", rest.count { it == ink.toArgb() } > 2_000)
        frames(20)
        assertEquals("at rest nothing moves", 0, differing(rest, region("drop").first))
        compose.runOnIdle { active = true }
        frames(30)
        val working = region("drop").first
        assertTrue("at work its edge moves and something moves about it", differing(rest, working) > 200)
        frames(12)
        assertTrue(differing(working, region("drop").first) > 20)
        compose.runOnIdle { active = false }
        frames(60)
        assertEquals("when the work is done it is the drop it was", 0, differing(rest, region("drop").first))
        // With motion off a drop at work is the drop, still.
        compose.runOnIdle { preferences = PocketGlassPreferences(false, false, false); active = true }
        frames(10)
        val still = region("drop").first
        frames(20)
        assertEquals(0, differing(still, region("drop").first))
        assertEquals(0, differing(rest, still))
    }

    @Test fun aClusterIsOneDropThatPartsIntoSeveral() {
        var spread by mutableFloatStateOf(0f)
        content { Box(Modifier.padding(20.dp)) { PLiquidCluster(3, Modifier.testTag("cluster"), size = 24.dp, step = 36.dp, spread = { spread }, fill = ink) } }
        val node = compose.onNodeWithTag("cluster").fetchSemanticsNode().boundsInRoot
        val drop = (node.height).toInt()
        assertEquals("it keeps room for all three wherever they stand", drop + 2f * (drop * 36 / 24), node.width, 3f)
        val gathered = span("cluster")!!
        assertTrue("gathered, they are one drop: $gathered", gathered.first <= 1 && gathered.last <= drop + 1)
        compose.runOnIdle { spread = .55f }
        val parting = span("cluster")!!
        assertTrue("parting, the body is drawn out: $parting", parting.last > drop * 1.6f && parting.last < node.width.toInt() - 4)
        // Half-way they are still one body: there is ink all the way along its middle.
        val (pixels, width) = region("cluster")
        val middle = pixels.size / width / 2
        assertTrue((parting.first..parting.last).all { pixels[middle * width + it] == ink.toArgb() })
        compose.runOnIdle { spread = 1f }
        val parted = span("cluster")!!
        assertTrue("parted, each stands in its own place: $parted", parted.last >= node.width.toInt() - 3)
        val (apart, across) = region("cluster")
        assertTrue("and they are apart: there is a gap between them", (0 until across).any { x -> (0 until apart.size / across).none { y -> apart[y * across + x] == ink.toArgb() } })
        // Gathered at the far end, the one drop stands where the last would.
        content { Box(Modifier.padding(20.dp)) { PLiquidCluster(3, Modifier.testTag("cluster"), size = 24.dp, step = 36.dp, spread = { 0f }, anchor = 1f, fill = ink) } }
        assertTrue(span("cluster")!!.first >= node.width.toInt() - drop - 2)
    }

    @Test fun aSlidingThumbIsDrawnOutBetweenTheItemItLeavesAndTheOneItGoesTo() {
        compose.mainClock.autoAdvance = false
        var selected by mutableIntStateOf(0)
        content {
            val slide = rememberPSlide(3, selected, haptic = null) { selected = it }
            val path = remember { Path() }
            Box(Modifier.padding(20.dp).size(180.dp, 40.dp).testTag("row").drawBehind { drawLiquidThumb(path, slide, size.width / 3f, 16.dp.toPx(), ink) })
        }
        frames(4)
        val rest = span("row")!!
        val item = compose.onNodeWithTag("row").fetchSemanticsNode().boundsInRoot.width.toInt() / 3
        val round = rest.last - rest.first
        assertTrue("at rest it is a drop in the middle of the first item: $rest", rest.first > 0 && rest.last < item && round in (item / 2)..item)
        compose.runOnIdle { selected = 2 }
        var widest = 0
        repeat(40) { frames(1); span("row")?.let { widest = maxOf(widest, it.last - it.first) } }
        assertTrue("on its way it reaches from one to the other ($widest against $round)", widest > round * 1.6f)
        frames(60)
        val landed = span("row")!!
        assertTrue("it is a drop again, over the item chosen: $landed", landed.first > item * 2 && landed.last - landed.first in (round - 2)..(round + 2))
    }
}
