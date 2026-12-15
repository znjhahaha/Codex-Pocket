package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.PreviewOffer
import dev.codexpocket.app.ui.kit.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The page a conversation is serving, drawn out of the right edge of its transcript by a swipe to the left. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PreviewPullUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private var opened = 0
    private var port by mutableStateOf<Int?>(4173)
    private lateinit var pull: PreviewPull

    private fun show() {
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") { CompositionLocalProvider(LocalPocketGlass provides false,
                LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) {
                BoxWithConstraints(Modifier.fillMaxSize()) {
                    pull = rememberPreviewPull()
                    LazyColumn(Modifier.fillMaxSize().previewPull(pull, port != null) { opened++ }.testTag("transcript")) {
                        item { Row(Modifier.fillMaxWidth().height(120.dp).horizontalScroll(rememberScrollState()).testTag("wide")) { Spacer(Modifier.size(2000.dp, 120.dp)) } }
                        items(40) { PText("第 $it 行", Modifier.fillMaxWidth().padding(16.dp)) }
                    }
                    PreviewPullTab(pull, port, maxHeight, 60.dp, 120.dp)
                }
            } }
        } }
        compose.waitForIdle()
    }
    private fun drag(tag: String, from: Offset, by: Offset, steps: Int = 12) = compose.onNodeWithTag(tag).performTouchInput {
        down(from); repeat(steps) { moveBy(by / steps.toFloat(), 16) }; up()
    }

    @Test fun aSwipeToTheLeftPastTheMarkOpensThePageAndAShortOneDoesNot() {
        show()
        compose.onNodeWithTag("preview-pull-grip", useUnmergedTree = true).assertExists()
        // Short of the mark the tab comes out and goes back: nothing opens.
        drag("transcript", Offset(900f, 1400f), Offset(-150f, 0f))
        compose.waitForIdle()
        assertEquals(0, opened); assertEquals(0f, pull.drawn.value); assertFalse(pull.armed)
        // Past it, letting go opens the page.
        drag("transcript", Offset(950f, 1400f), Offset(-640f, 6f))
        compose.waitForIdle()
        assertEquals(1, opened); assertEquals(0f, pull.drawn.value)
        // A quick flick opens it however short it was.
        compose.onNodeWithTag("transcript").performTouchInput { down(Offset(900f, 1400f)); repeat(5) { moveBy(Offset(-40f, 0f), 8) }; up() }
        compose.waitForIdle()
        assertEquals(2, opened)
    }

    @Test fun whileItIsHeldTheTabFollowsTheFingerAndSaysWhenLettingGoWillOpen() {
        compose.mainClock.autoAdvance = false
        show()
        repeat(6) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
        val arm = with(compose.density) { PreviewPull.Arm.toPx() }
        compose.onNodeWithTag("transcript").performTouchInput { down(Offset(900f, 1400f)); moveBy(Offset(-60f, 0f), 16); moveBy(Offset(-90f, 0f), 16) }
        repeat(4) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
        assertTrue(pull.held); assertFalse(pull.armed)
        assertTrue("${pull.drawn.value}", pull.drawn.value in 60f..arm)
        compose.onNodeWithText("继续左滑", useUnmergedTree = true).assertExists()
        compose.onNodeWithText("预览 :4173", useUnmergedTree = true).assertExists()
        compose.onNodeWithTag("transcript").performTouchInput { moveBy(Offset(-300f, 0f), 16) }
        repeat(30) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
        assertTrue(pull.armed)
        // Past the mark it gives only a little: it never comes further out than it is wide.
        assertTrue("${pull.drawn.value}", pull.drawn.value > arm && pull.drawn.value < with(compose.density) { PreviewPull.Width.toPx() })
        compose.onNodeWithText("松手打开", useUnmergedTree = true).assertExists()
        // Taken back short of the mark and let go, nothing opens.
        compose.onNodeWithTag("transcript").performTouchInput { moveBy(Offset(330f, 0f), 16); up() }
        repeat(60) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
        assertEquals(0, opened); assertFalse(pull.held); assertEquals(0f, pull.drawn.value, .5f)
    }

    @Test fun otherDragsAreLeftToWhatTheyBelongTo() {
        show()
        // To the right is the way back, up and down is the transcript's own, and sideways inside something that scrolls sideways is its.
        drag("wide", Offset(800f, 100f), Offset(-500f, 0f))
        drag("transcript", Offset(300f, 1400f), Offset(500f, 0f))
        drag("transcript", Offset(600f, 1800f), Offset(-30f, -900f))
        compose.waitForIdle()
        assertEquals(0, opened); assertEquals(0f, pull.drawn.value)
        // With no page to open there is nothing on the edge and nothing to draw out.
        port = null
        compose.waitForIdle()
        compose.onNodeWithTag("preview-pull-grip", useUnmergedTree = true).assertDoesNotExist()
        drag("transcript", Offset(900f, 1400f), Offset(-500f, 0f))
        compose.waitForIdle()
        assertEquals(0, opened)
    }

    private var served by mutableStateOf<Int?>(null)
    private var mentioned by mutableStateOf(listOf<Int>())
    private var last by mutableStateOf<Int?>(null)
    private var changed by mutableStateOf<String?>(null)
    private var busy by mutableStateOf(false)
    private var away by mutableStateOf(false)
    private val answers = mutableMapOf<Int, Boolean>()
    private val asked = mutableListOf<Int>()
    private var offered: PreviewOffer? = null

    private fun frames(count: Int) = repeat(count) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
    /** The edge as the conversation has it: what is offered is worked out, and the computer is asked before anything is said. */
    private fun showOffer() {
        compose.mainClock.autoAdvance = false
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") { CompositionLocalProvider(LocalPocketGlass provides false,
                LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) {
                BoxWithConstraints(Modifier.fillMaxSize()) {
                    pull = rememberPreviewPull()
                    val offer = rememberPreviewOffer(pull, "chat", true, served, mentioned, last, changed, busy, away) { asked += it; answers[it] == true }
                    SideEffect { offered = offer }
                    LazyColumn(Modifier.fillMaxSize().previewPull(pull, offer != null) { opened++ }.testTag("transcript")) {
                        items(40) { PText("第 $it 行", Modifier.fillMaxWidth().padding(16.dp)) }
                    }
                    PreviewPullTab(pull, offer?.port, maxHeight, 60.dp, 120.dp) { opened++ }
                }
            } }
        } }
        frames(4)
    }

    @Test fun aTerminalsPageIsPointedOutOnceTheComputerAnswersForItAndATapOnTheTabOpensIt() {
        served = 4173; answers[4173] = true
        showOffer()
        // The grip is on the edge at once; nothing is said before the computer has been asked.
        compose.onNodeWithTag("preview-pull-grip", useUnmergedTree = true).assertExists()
        frames(40)
        assertTrue(asked.isEmpty()); assertNull(pull.hint); assertEquals(0f, pull.shown)
        frames(120)
        assertEquals(listOf(4173), asked); assertEquals(PreviewHint.Serving, pull.hint)
        // It is out as far as what it says, and says why it came.
        assertTrue("${pull.shown} of ${pull.reach}", pull.reach > 0f && pull.shown >= pull.reach * .9f)
        compose.onNodeWithText("页面已就绪，左滑打开", useUnmergedTree = true).assertExists()
        compose.onNodeWithTag("preview-pull-edge").assertHasClickAction().performClick()
        frames(40)
        assertEquals(1, opened); assertNull(pull.hint); assertEquals(0f, pull.shown, .5f)
        // Said once: the same page coming back is not announced again, and the computer is not asked again.
        served = null; frames(6); served = 4173; frames(220)
        assertEquals(listOf(4173), asked); assertNull(pull.hint)
    }

    @Test fun aPortNothingAnswersOnIsNeverPointedOutAndAPageCodexOnlyNamedIsOfferedOnceItAnswers() {
        mentioned = listOf(5180)
        showOffer()
        frames(600)
        // Asked a few times while a server might still be starting, then left alone: named is not there.
        assertEquals(listOf(5180, 5180, 5180), asked); assertNull(offered); assertNull(pull.hint)
        compose.onNodeWithTag("preview-pull-grip", useUnmergedTree = true).assertDoesNotExist()
        // Another page Codex names answers: it is offered, and said to be Codex's.
        answers[5190] = true; mentioned = listOf(5190, 5180)
        frames(170)
        assertEquals(PreviewOffer(5190, PreviewOffer.Source.Mentioned), offered); assertEquals(PreviewHint.Mentioned, pull.hint)
        compose.onNodeWithText("Codex 起的页面，左滑打开", useUnmergedTree = true).assertExists()
        compose.onNodeWithText("预览 :5190", useUnmergedTree = true).assertExists()
        // Left alone it goes back into the edge by itself, and the grip stays.
        frames(420)
        assertNull(pull.hint); assertEquals(0f, pull.shown, .5f); assertEquals(0, opened)
        compose.onNodeWithTag("preview-pull-grip", useUnmergedTree = true).assertExists()
    }

    @Test fun theGripTappedSaysHowAndTheTabStandingOutOpensALittleFurtherOn() {
        last = 3000
        showOffer()
        frames(20)
        // A page only looked at before is offered without a word, and nothing is asked of the computer.
        assertEquals(PreviewOffer(3000, PreviewOffer.Source.Last), offered); assertNull(pull.hint); assertTrue(asked.isEmpty())
        compose.onNodeWithTag("preview-pull-edge").performClick()
        frames(60)
        assertEquals(PreviewHint.Asked, pull.hint); assertEquals(0, opened)
        compose.onNodeWithText("左滑或点一下打开", useUnmergedTree = true).assertExists()
        val stood = pull.shown
        // A nudge on it is not a swipe: it stays shut and goes back.
        compose.onNodeWithTag("preview-pull-edge").performTouchInput { down(center); moveBy(Offset(-30f, 0f), 16); moveBy(Offset(-30f, 0f), 16) }
        frames(3)
        assertTrue(pull.held); assertFalse(pull.armed); assertTrue("${pull.shown} from $stood", pull.shown >= stood - 1f)
        compose.onNodeWithTag("preview-pull-edge").performTouchInput { up() }
        frames(80)
        assertEquals(0, opened); assertNull(pull.hint); assertEquals(0f, pull.shown, .5f)
        // Out again, a short pull from where it stands opens the page: it does not have to be drawn the whole way twice.
        compose.onNodeWithTag("preview-pull-edge").performClick()
        frames(60)
        compose.onNodeWithTag("preview-pull-edge").performTouchInput { down(center); repeat(8) { moveBy(Offset(-25f, 0f), 16) } }
        frames(3)
        assertTrue(pull.armed)
        compose.onNodeWithText("松手打开", useUnmergedTree = true).assertExists()
        compose.onNodeWithTag("preview-pull-edge").performTouchInput { up() }
        frames(40)
        assertEquals(1, opened); assertEquals(0f, pull.shown, .5f)
    }

    @Test fun nothingIsSaidUnderAFingerWhatLiesOverTheTranscriptTakesItBackAndAFinishedChangeIsWorthALook() {
        served = 4173; answers[4173] = true; busy = true
        showOffer()
        frames(150)
        assertEquals(listOf(4173), asked); assertNull(pull.hint)
        busy = false; frames(60)
        assertEquals(PreviewHint.Serving, pull.hint)
        away = true; frames(60)
        assertNull(pull.hint); assertEquals(0f, pull.shown, .5f)
        // A turn that changed files ends while the page is covered: nothing is said then or later.
        changed = "t8"; frames(120)
        assertNull(pull.hint)
        away = false; frames(120)
        assertNull(pull.hint)
        // The next one ends in the open: the computer is asked again, and the page is worth a look.
        changed = "t9"; frames(120)
        assertEquals(PreviewHint.Changed, pull.hint); assertEquals(listOf(4173, 4173), asked)
        compose.onNodeWithText("改完了，左滑看看", useUnmergedTree = true).assertExists()
    }
}
