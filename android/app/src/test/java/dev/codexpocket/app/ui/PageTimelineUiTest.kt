package dev.codexpocket.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.serialization.json.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * When an open preview photographs its page for the conversation, with a stand-in for the page and for the camera,
 * and the strip those pictures are looked at and compared in.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PageTimelineUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var session: PreviewSession? = null
    private var due by mutableStateOf<PageTurn?>(null)
    private var kept by mutableStateOf(listOf<PageCapture>())
    private var keeping by mutableStateOf(true)
    private val taken = mutableListOf<PageOrder>()
    private var shots = 0
    private val drafts = mutableListOf<Pair<String, List<ByteArray>>>()
    @After fun stop() { scope.cancel() }

    private fun picture(color: Int, width: Int = 240, height: Int = 420) = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).apply { eraseColor(color) }
    private fun capture(turn: String, at: Long, late: Boolean = false, fresh: Boolean = true, y: Int = 0) =
        PageCapture("p$turn", turn, 5173, "/cart", 240, 420, 0, y, false, at, fresh = fresh, late = late, bytes = 10)

    /** The conversation's side: it says which turn the page shows and keeps what the preview hands it, as the chat does. */
    private fun link() = PreviewLink(onDraft = { text, pictures -> drafts += text to pictures }, timeline = if (!keeping) null else PageTimelineLink(due, kept,
        onCapture = { order, shot ->
            taken += order
            val (list, _) = PageTimelines.add(kept, pageCapture(order, 5173, shot, now = 1_000L + taken.size).copy(id = "n${taken.size}"))
            kept = list
        }))

    private fun preview() {
        val proxy = PreviewProxy(5173, { method, _, _ ->
            if (method == "preview/open") buildJsonObject { put("previewId", "p"); put("title", "商店"); put("path", "/cart") } else buildJsonObject {}
        }, scope)
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") { CompositionLocalProvider(LocalPocketGlass provides false,
                LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) { PocketOverlayHost {
                PreviewScreen(5173, { proxy.also { it.open() } }, onClose = {}, link = link(),
                    camera = { shown -> shots++; PageShot(ViewPosition(shown.path, 240, 420, 0, 0, shown.desktop), picture(android.graphics.Color.WHITE)) }) { s, _ ->
                    session = s
                    Box(Modifier.fillMaxSize().background(Color.White).testTag("preview-page"))
                }
            } } }
        } }
        compose.waitForIdle()
        compose.waitUntil(10_000) { compose.onAllNodesWithTag("preview-page").fetchSemanticsNodes().isNotEmpty() }
    }
    /** The page finishes loading a document, as the WebView reports it. */
    private fun loaded() = compose.runOnIdle { session!!.navigated(); session!!.loading = false }
    private fun pass(millis: Long = PageTimelines.SETTLE_MILLIS + 400) = repeat((millis / 16).toInt()) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }

    @Test fun aTurnThatEndsInFrontOfThePreviewIsPhotographedOnceAndAgainOnlyWhenThePageIsLoadedAgain() {
        preview()
        loaded()
        pass()
        assertEquals("no turn has changed anything: nothing to keep a picture of", 0, shots)
        // The wait is counted in frames: a clock that runs by itself runs the whole of it out in the first waitForIdle.
        compose.mainClock.autoAdvance = false
        compose.runOnIdle { due = PageTurn("t1", 500) }
        pass(PageTimelines.SETTLE_MILLIS - 400)
        assertEquals("the page is left alone a moment first", 0, shots)
        pass(800)
        assertEquals(listOf(PageOrder(PageTurn("t1", 500), fresh = false, late = false)), taken)
        assertEquals(listOf("t1"), kept.map { it.turn })
        pass(5_000)
        assertEquals("one picture for the turn, however long the page stays open", 1, shots)
        // The reader loads the page again: now it shows what the turn changed for certain, and the picture is taken again.
        loaded()
        pass()
        assertEquals(PageOrder(PageTurn("t1", 500), fresh = true, late = false), taken.last())
        assertEquals(listOf(true), kept.map { it.fresh })
        loaded()
        pass()
        assertEquals("and that picture stands", 2, shots)
        // The next turn that changes files gets a picture of its own.
        compose.runOnIdle { due = null }
        pass()
        compose.runOnIdle { due = PageTurn("t2") }
        pass()
        assertEquals(listOf("t1", "t2"), kept.map { it.turn })
        assertEquals(3, shots)
    }

    @Test fun aTurnThatEndedBeforeThePreviewWasOpenedIsPhotographedThenAndMarkedAsTakenLater() {
        due = PageTurn("t7", 500)
        preview()
        pass()
        assertEquals("not before there is a page", 0, shots)
        loaded()
        pass()
        assertEquals(listOf(PageOrder(PageTurn("t7", 500), fresh = true, late = true)), taken)
        assertTrue(kept.single().late)
    }

    @Test fun aPageBeingMarkedOrOneThatCouldNotBeHadIsNotPhotographed() {
        preview()
        loaded()
        compose.runOnIdle { session!!.annotate(PreviewMode.Tap); session!!.picked("""{"selector":"#a","tag":"H1","text":"购物车","x":16,"y":80,"width":200,"height":32}""") }
        compose.runOnIdle { due = PageTurn("t1") }
        pass(3_000)
        assertEquals("marks are the reader's, not the page's", 0, shots)
        compose.runOnIdle { session!!.clear(); session!!.annotate(PreviewMode.Browse) }
        pass()
        assertEquals(1, shots)
        // A document that failed to load is the browser's own page, not the conversation's.
        compose.runOnIdle { due = PageTurn("t2"); session!!.navigated(); session!!.unreachable = true; session!!.loading = false }
        pass(3_000)
        assertEquals(1, shots)
    }

    @Test fun aConversationThatKeepsNoPicturesIsNeverPhotographed() {
        keeping = false
        due = PageTurn("t1")
        preview()
        loaded()
        pass(3_000)
        assertEquals(0, shots)
    }

    private val asked = mutableListOf<Pair<String, Int>>()
    private var closed = 0
    private fun day(day: Int, hour: Int, minute: Int) = java.time.ZonedDateTime.of(2026, 1, day, hour, minute, 0, 0, java.time.ZoneId.systemDefault()).toInstant().toEpochMilli()
    private val first = capture("t1", day(5, 9, 30))
    private val second = capture("t2", day(6, 18, 5), late = true)
    private val third = capture("t3", day(7, 7, 45))

    private fun compare(opened: Boolean, captures: List<PageCapture>) {
        kept = captures
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") { CompositionLocalProvider(LocalPocketGlass provides false,
                LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) { PocketOverlayHost {
                Box(Modifier.fillMaxSize().background(Color.White))
                ComparePicker(null, { closed++ }, PageTimelineLink(captures = kept, picture = { capture, side ->
                    asked += capture.turn to side
                    picture(if (capture.turn == "t1") android.graphics.Color.RED else android.graphics.Color.BLUE)
                }), opened = opened) { note, pictures -> drafts += note to pictures }
            } } }
        } }
        compose.waitForIdle()
        pass(600)
    }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()

    @Test fun theStripShowsEachPictureUnderItsTurnsTimeAndTheOneTappedLarge() {
        compare(opened = true, listOf(first, second, third))
        compose.onAllNodesWithText("界面变化").onFirst().assertIsDisplayed()
        for (turn in listOf("t1", "t2", "t3")) compose.onNodeWithTag("page-thumb:$turn").assertIsDisplayed()
        assertEquals("1/5 09:30", pageTime(first.time))
        compose.onNodeWithTag("page-thumb:t1").assert(hasContentDescription("1/5 09:30"))
        // A picture taken at a later opening of the page says so, on the strip and under the picture itself.
        compose.onNodeWithTag("page-thumb:t2").assert(hasContentDescription("1/6 18:05 · 补拍"))
        assertTrue("the latest is shown large until another is tapped", exists("page-large:t3"))
        // Under a picture as tall as a phone's page, with the button it speaks for: the sheet is scrolled to it.
        compose.onNodeWithText("点两张来对比").performScrollTo().assertIsDisplayed()
        compose.onNodeWithTag("page-timeline-compare").assertIsNotEnabled()
        compose.onNodeWithTag("page-thumb:t2").performClick()
        pass(600)
        assertTrue(exists("page-large:t2")); assertFalse(exists("page-large:t3"))
        compose.onNodeWithText("这一轮结束时没开着预览，画面是 1/6 18:05 打开时补拍的").assertExists()
        compose.onNodeWithTag("page-thumb:t2").assert(SemanticsMatcher.expectValue(SemanticsProperties.Selected, true))
        compose.onNodeWithTag("page-timeline-compare").assertIsNotEnabled()
        // Tapped again it is let go; the two tapped last are the pair.
        compose.onNodeWithTag("page-thumb:t2").performClick()
        compose.onNodeWithTag("page-thumb:t3").performClick()
        compose.onNodeWithTag("page-thumb:t1").performClick()
        pass(600)
        compose.onNodeWithTag("page-thumb:t2").assert(SemanticsMatcher.expectValue(SemanticsProperties.Selected, false))
        compose.onNodeWithTag("page-timeline-compare").assertIsEnabled()
        assertTrue("thumbnails are read small", asked.any { it == ("t1" to 400) })
    }

    @Test fun choosingTwoOpensTheComparerOnThatPairTheEarlierOneFirst() {
        compare(opened = true, listOf(first, second, third))
        compose.onNodeWithTag("page-thumb:t3").performClick()
        compose.onNodeWithTag("page-thumb:t1").performClick()
        pass(300)
        compose.onNodeWithTag("page-timeline-compare").performScrollTo().performClick()
        compose.waitUntil(10_000) { exists("page-timeline-back") }
        pass(600)
        assertFalse(exists("page-timeline-strip"))
        // The comparer is the one the preview has: the same view twice can be dragged across, and says whose time each side is.
        compose.onNodeWithText("拖动对比").assertExists()
        compose.onNodeWithText("1/5 09:30").assertExists()
        compose.onNodeWithText("1/7 07:45").assertExists()
        assertTrue("the pair is read whole", asked.containsAll(listOf("t1" to 3000, "t3" to 3000)))
        compose.onNodeWithText("加入草稿").performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals(1, closed)
        assertTrue(drafts.single().first.startsWith("界面变化"))
        assertEquals(1, drafts.single().second.size)
    }

    @Test fun picturesOfDifferentViewsAreSetSideBySideAndTheStripIsOneStepBack() {
        compare(opened = true, listOf(first, third.copy(y = 900)))
        compose.onNodeWithTag("page-thumb:t1").performClick()
        compose.onNodeWithTag("page-thumb:t3").performClick()
        pass(300)
        compose.onNodeWithTag("page-timeline-compare").performScrollTo().performClick()
        compose.waitUntil(10_000) { exists("page-timeline-back") }
        pass(300)
        compose.onNodeWithText("画面未对齐，已并排显示").assertExists()
        compose.onNodeWithTag("page-timeline-back").performClick()
        pass(600)
        assertTrue(exists("page-timeline-strip"))
    }

    @Test fun theWayInIsOnlyThereOnceThereArePictures() {
        compare(opened = false, emptyList())
        compose.onNodeWithText("选择两张截图").assertIsDisplayed()
        assertFalse(exists("page-timeline-entry"))
        compose.runOnIdle { kept = listOf(first, third) }
        pass(300)
        compose.onNodeWithText("界面变化 · 2").assertIsDisplayed()
        compose.onNodeWithTag("page-timeline-entry").performClick()
        pass(600)
        assertTrue(exists("page-timeline-strip"))
        compose.onNodeWithTag("page-timeline-leave").performClick()
        pass(600)
        assertFalse(exists("page-timeline-strip"))
        compose.onNodeWithText("选择两张截图").assertIsDisplayed()
    }

    @Test fun aTimeIsSaidAloneTodayAndWithItsDayBefore() {
        val zone = java.time.ZoneId.of("Asia/Shanghai")
        val now = java.time.ZonedDateTime.of(2026, 12, 19, 22, 0, 0, 0, zone).toInstant().toEpochMilli()
        assertEquals("09:05", pageTime(java.time.ZonedDateTime.of(2026, 12, 19, 9, 5, 0, 0, zone).toInstant().toEpochMilli(), now, zone))
        assertEquals("12/18 23:59", pageTime(java.time.ZonedDateTime.of(2026, 12, 18, 23, 59, 0, 0, zone).toInstant().toEpochMilli(), now, zone))
    }
}
