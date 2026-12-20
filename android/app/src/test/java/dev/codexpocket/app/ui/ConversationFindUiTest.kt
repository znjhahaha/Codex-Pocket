package dev.codexpocket.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.PocketApplication
import dev.codexpocket.app.PocketLanguage
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.coroutines.launch
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The find bar over a list that stands in for the transcript, and the mark a row gone to is given. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@OptIn(ExperimentalTestApi::class)
class ConversationFindUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val find = ConversationFindState()
    private val list = LazyListState()
    private val gone = mutableListOf<String>()
    private var older = 0
    private var more by mutableStateOf(false)
    private var reading by mutableStateOf(false)
    private var exhausted by mutableStateOf(false)
    private var mounted by mutableStateOf(true)

    private fun asked(turn: Int, text: String) = TimelineItem.from("turn-$turn", buildJsonObject {
        put("id", "user"); put("type", "userMessage"); put("content", buildJsonArray { add(buildJsonObject { put("type", "text"); put("text", text) }) })
    }, true)
    private fun said(turn: Int, text: String) = TimelineItem.from("turn-$turn", buildJsonObject { put("id", "answer"); put("type", "agentMessage"); put("text", text) }, true)
    /** Twelve turns; the answer of the second, the question of the fifth and the answer of the tenth say "needle". */
    private fun turn(index: Int) = listOf(asked(index, if (index == 4) "Is the Needle here?" else "Question $index"),
        said(index, if (index == 1 || index == 9) "A needle, in answer $index" else "Answer $index"))
    private val held = (0 until 12).flatMap(::turn)
    private val first = said(1, "").key
    private val second = asked(4, "").key
    private val third = said(9, "").key
    // No turn says how it ended, so nothing is folded: every message is a row.
    private fun rowsOf(items: List<TimelineItem>): List<TranscriptRow> = ConversationPresentation.rows(NativeTimeline(items.associateByTo(linkedMapOf()) { it.key }))
    private var rows by mutableStateOf(rowsOf(held))

    private fun content() {
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            CompositionLocalProvider(LocalPocketGlass provides false, LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) {
                if (mounted) Box(Modifier.fillMaxSize()) {
                    val keys = remember(rows) { listOf("history-control") + rows.map { it.key } + "timeline-end" }
                    val scope = rememberCoroutineScope()
                    LazyColumn(state = list, modifier = Modifier.fillMaxSize().testTag("rows"), contentPadding = PaddingValues(top = rememberFindInset(find, list))) {
                        items(keys, key = { it }) { key -> Box(Modifier.fillMaxWidth().height(200.dp).testTag("row:$key")) }
                    }
                    ConversationFindBar(find, rows, keys, list, more, reading, exhausted, onOlder = { older++ },
                        onGo = { row -> gone += row; scope.launch { list.scrollToItem(keys.indexOf(row)) } })
                }
            }
        } } }
        compose.waitForIdle()
    }
    private fun open() { compose.runOnIdle { find.open() }; compose.waitUntil(5_000) { exists("conversation-find-bar") } }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun field() = compose.onNodeWithTag("conversation-find-field")
    private fun type(text: String) = field().performTextReplacement(text)
    /** The count once the conversation has been read through for what is typed: that is done off the main thread. */
    private fun count(text: String) {
        compose.waitUntil(5_000) { compose.onAllNodes(hasTestTag("conversation-find-count") and hasText(text)).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("conversation-find-count").assertIsDisplayed()
    }

    @Test fun typingSaysHowManyMessagesSayItAndGoesToTheOneNearestWhatIsOnScreen() {
        content()
        assertFalse(exists("conversation-find-bar"))
        assertEquals(0, find.room)
        open()
        compose.waitUntil(5_000) { runCatching { field().assertIsFocused() }.isSuccess }
        compose.onNodeWithText("在对话中查找").assertIsDisplayed()
        assertTrue("the transcript makes room for the bar", find.room > 0)
        type("n")
        compose.waitForIdle()
        assertFalse("one character is not looked for", exists("conversation-find-count"))
        compose.onNodeWithTag("conversation-find-next").assertIsNotEnabled()
        type("NEEDLE ")
        count("1/3")
        compose.onNodeWithTag("conversation-find-count").assert(hasContentDescription("第 1 个，共 3 个"))
        assertEquals(listOf(first), gone)
        compose.onNodeWithTag("row:$first").assertIsDisplayed()
        // Both ways round have a name for a reader who cannot see the arrows.
        compose.onNodeWithContentDescription("上一个").assertIsEnabled()
        compose.onNodeWithContentDescription("下一个").assertIsEnabled()
        compose.onNodeWithContentDescription("关闭").assertHasClickAction()
    }

    @Test fun nextAndPreviousGoFromMatchToMatchAndRoundTheEnds() {
        content()
        open()
        type("needle")
        count("1/3")
        compose.onNodeWithTag("conversation-find-next").performClick()
        count("2/3")
        compose.onNodeWithTag("row:$second").assertIsDisplayed()
        compose.onNodeWithTag("conversation-find-next").performClick()
        count("3/3")
        compose.onNodeWithTag("conversation-find-next").performClick()
        count("1/3")
        compose.onNodeWithTag("conversation-find-previous").performClick()
        count("3/3")
        compose.onNodeWithTag("row:$third").assertIsDisplayed()
        compose.onNodeWithTag("conversation-find-previous").performClick()
        count("2/3")
        assertEquals(listOf(first, second, third, first, third, second), gone)
        // The keyboard's own search key is the way to the next one.
        field().performImeAction()
        count("3/3")
    }

    @Test fun aFindBeginsBelowWhatHasBeenReadPastAndIsNotMovedByWhatTheConversationDoesMeanwhile() {
        content()
        // The reader is at the seventh turn: the match at or after it is the third, not the first.
        compose.onNodeWithTag("rows").performScrollToIndex(1 + 2 * 6)
        open()
        type("needle")
        count("3/3")
        assertEquals(listOf(third), gone)
        // A reply that says the words arrives: it is counted, and the reader stays at the message they are at.
        compose.runOnIdle { rows = rowsOf(held + asked(12, "more?") + said(12, "another needle")) }
        count("3/4")
        assertEquals(listOf(third), gone)
        // Other words begin again from what is on screen.
        type("answer 1")
        count("2/3")
        assertEquals(said(10, "").key, gone.last())
    }

    @Test fun wordsNobodySaidAreSaidToHaveNoResultAndTheArrowsLeadNowhere() {
        content()
        open()
        type("zebra")
        count("无结果")
        compose.onNodeWithTag("conversation-find-previous").assertIsNotEnabled()
        compose.onNodeWithTag("conversation-find-next").assertIsNotEnabled()
        assertTrue(gone.isEmpty())
        assertFalse("a conversation read to its beginning offers nothing further", exists("conversation-find-older"))
    }

    @Test fun lookingFurtherBackReadsOnePageSaysSoAndGoesToWhatItFinds() {
        more = true
        content()
        compose.onNodeWithTag("rows").performScrollToIndex(1 + 2 * 6)
        open()
        assertFalse("nothing to look further back for yet", exists("conversation-find-older"))
        type("zebra")
        count("无结果")
        compose.onNodeWithTag("conversation-find-older").assertIsDisplayed().assertIsEnabled()
        compose.onNodeWithText("继续向前查找").assertIsDisplayed()
        val room = find.room
        compose.onNodeWithTag("conversation-find-older").performClick()
        compose.runOnIdle { assertEquals(1, older); reading = true }
        // The mark that turns is part of the action it stands in.
        compose.waitUntil(5_000) { compose.onAllNodesWithTag("conversation-find-reading", useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("conversation-find-older").assertIsNotEnabled()
        // The page arrives above what was held, and a message in it says the words.
        val old = listOf(asked(-1, "A zebra?"), said(-1, "No zebra"))
        compose.runOnIdle { rows = rowsOf(old + held); reading = false }
        count("2/2")
        assertEquals("the nearest above what is on screen", listOf(old[1].key), gone)
        assertEquals("the bar is as tall as it was", room, find.room)
        // The last page: that is said, to the reader who asked.
        compose.runOnIdle { more = false; exhausted = true }
        compose.waitUntil(5_000) { exists("conversation-find-exhausted") }
        compose.onNodeWithText("已查到最早的记录").assertIsDisplayed()
        assertFalse(exists("conversation-find-older"))
    }

    @Test fun theEndOfTheRecordIsNotAnnouncedToAReaderWhoNeverAskedForMore() {
        exhausted = true
        content()
        open()
        type("needle")
        count("1/3")
        assertFalse(exists("conversation-find-exhausted"))
        assertFalse(exists("conversation-find-older"))
    }

    @Test fun closingPutsTheBarAwayWithWhatWasTypedAndBackAndEscapeCloseItToo() {
        content()
        open()
        type("needle")
        count("1/3")
        compose.onNodeWithTag("conversation-find-close").performClick()
        compose.waitUntil(5_000) { !exists("conversation-find-bar") }
        compose.runOnIdle { assertFalse(find.open); assertEquals(0, find.room) }
        // Opened again it is empty: nothing of the last find is left on it.
        open()
        assertEquals("", field().fetchSemanticsNode().config[SemanticsProperties.EditableText].text)
        assertFalse(exists("conversation-find-count"))
        compose.waitUntil(5_000) { runCatching { field().assertIsFocused() }.isSuccess }
        compose.runOnIdle { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.waitUntil(5_000) { !exists("conversation-find-bar") }
        compose.runOnIdle { assertFalse(find.open) }
        open()
        compose.waitUntil(5_000) { runCatching { field().assertIsFocused() }.isSuccess }
        field().performKeyInput { pressKey(Key.Escape) }
        compose.waitUntil(5_000) { !exists("conversation-find-bar") }
        // Closed, Back is the page's again.
        compose.runOnIdle { assertFalse(find.open) }
    }

    private lateinit var view: android.view.View
    private fun pixel(x: Int, y: Int): Int = compose.runOnIdle {
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        view.draw(android.graphics.Canvas(bitmap))
        bitmap.getPixel(x, y).also { bitmap.recycle() }
    }
    private fun frames(millis: Long) = repeat((millis / 16).toInt()) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }

    private fun marked(motion: Boolean): TranscriptMark {
        val mark = TranscriptMark()
        compose.mainClock.autoAdvance = false
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            view = LocalView.current
            CompositionLocalProvider(LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, motion)) {
                Column(Modifier.fillMaxSize().background(Color.White).padding(horizontal = 24.dp)) {
                    repeat(3) { index -> Box(Modifier.fillMaxWidth().height(100.dp).testTag("marked:$index").transcriptMark(mark, "row$index", Color.Red)) }
                    TranscriptMarkEffect(mark)
                }
            }
        } } }
        frames(64)
        return mark
    }
    private fun colour(index: Int) = compose.onNodeWithTag("marked:$index").fetchSemanticsNode().boundsInRoot.center.let { pixel(it.x.toInt(), it.y.toInt()) }

    @Test fun aRowGoneToIsTintedForAMomentAndNoOtherRowIs() {
        val mark = marked(motion = true)
        val plain = colour(1)
        compose.runOnIdle { mark.show("row1") }
        frames(96)
        assertTrue("the tint comes in, it is not switched on: ${mark.level.value}", mark.level.value > 0f && mark.level.value < 1f)
        frames(400)
        assertEquals(1f, mark.level.value, 0f)
        assertEquals(android.graphics.Color.RED, colour(1))
        assertEquals(plain, colour(0)); assertEquals(plain, colour(2))
        frames(TranscriptMarkMillis)
        assertTrue("it has begun to fade: ${mark.level.value}", mark.level.value < 1f)
        frames(3_000)
        assertNull(mark.row)
        assertEquals(plain, colour(1))
        // The same row marked again is tinted again.
        compose.runOnIdle { mark.show("row1") }
        frames(400)
        assertEquals(android.graphics.Color.RED, colour(1))
    }

    @Test fun withMotionOffTheMarkIsThereAtOnceAndGoneAfterItsMoment() {
        val mark = marked(motion = false)
        val plain = colour(2)
        compose.runOnIdle { mark.show("row2") }
        frames(64)
        assertEquals(android.graphics.Color.RED, colour(2))
        assertEquals(plain, colour(1))
        frames(TranscriptMarkMillis + 200)
        assertNull(mark.row)
        assertEquals(plain, colour(2))
    }

    @Test fun aPageComeBackToWithItsBarOpenIsAsItWasLeftAndDoesNotRaiseTheKeyboardAgain() {
        content()
        open()
        type("needle")
        count("1/3")
        compose.onNodeWithTag("conversation-find-next").performClick()
        count("2/3")
        compose.waitForIdle()
        val room = find.room
        val row = compose.onNodeWithTag("row:$second").fetchSemanticsNode().boundsInRoot
        val bar = compose.onNodeWithTag("conversation-find-bar").fetchSemanticsNode().boundsInRoot
        assertTrue("the row gone to is clear of the bar: $row under $bar", row.top >= bar.bottom)
        // The reader opens something over the conversation and comes back: its page is composed anew.
        compose.runOnIdle { mounted = false }
        compose.waitForIdle()
        assertFalse(exists("conversation-find-bar"))
        compose.runOnIdle { mounted = true }
        compose.waitUntil(5_000) { exists("conversation-find-bar") }
        count("2/3")
        compose.waitForIdle()
        assertEquals(room, find.room)
        assertEquals("the rows are where they were", row, compose.onNodeWithTag("row:$second").fetchSemanticsNode().boundsInRoot)
        assertEquals("needle", field().fetchSemanticsNode().config[SemanticsProperties.EditableText].text)
        field().assertIsNotFocused()
        assertEquals("and nothing was gone to again", listOf(first, second), gone)
    }

    @Test fun inEnglishTheBarSpeaksEnglishAndLeavesWhatWasTypedAlone() {
        val before = PocketLanguage.choice
        try {
            compose.runOnIdle { PocketLanguage.choose(PocketLanguage.English) }
            more = true
            content()
            open()
            compose.onNodeWithText("Find in conversation").assertIsDisplayed()
            type("斑马")
            count("No results")
            compose.onNodeWithText("Search further back").assertIsDisplayed()
            type("needle")
            count("1/3")
            compose.onNodeWithTag("conversation-find-count").assert(hasContentDescription("1 of 3"))
            for (label in listOf("Previous", "Next", "Close")) compose.onNodeWithContentDescription(label).assertExists()
            compose.onNodeWithTag("conversation-find-older").performClick()
            compose.runOnIdle { more = false; exhausted = true }
            compose.onNodeWithText("Searched back to the start").assertIsDisplayed()
        } finally {
            compose.runOnIdle { PocketLanguage.choose(before) }
        }
    }

    @Test fun openedFromItsMenuTheFieldTakesTheFocusOnceTheMenuHasLeft() {
        val state = PocketState(computerId = "pc", selected = ChatEntity(ThreadKey("pc", "store", "t"), "native", "cli", "Saved", "", "D:/project", 0, "idle", false))
        var menu by mutableStateOf(true)
        // The real layers: while the menu is there, and while it leaves, the page under it can take no focus.
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") { PocketBackdrop {
            Box(Modifier.fillMaxSize()) {
                val keys = remember(rows) { listOf("history-control") + rows.map { it.key } + "timeline-end" }
                LazyColumn(state = list, modifier = Modifier.fillMaxSize(), contentPadding = PaddingValues(top = rememberFindInset(find, list))) {
                    items(keys, key = { it }) { key -> Box(Modifier.fillMaxWidth().height(200.dp).testTag("row:$key")) }
                }
                ConversationFindBar(find, rows, keys, list, more, reading, exhausted, onOlder = { older++ }, onGo = { gone += it })
            }
            if (menu) ConversationPanel(state, (compose.activity.application as PocketApplication).repository, null, { menu = false }, null, onFind = find::open)
        } } } }
        compose.onNodeWithTag("conversation-menu-find").performClick()
        compose.waitUntil(5_000) { find.open && !exists("conversation-menu-find") }
        compose.waitUntil(5_000) { runCatching { field().assertIsFocused() }.isSuccess }
        type("needle")
        count("1/3")
    }

    @Test fun theConversationsMenuOpensTheFindAndPutsItselfAway() {
        val chat = ChatEntity(ThreadKey("pc", "store", "t"), "native", "cli", "Saved", "", "D:/project", 0, "idle", false)
        val state = PocketState(computerId = "pc", selected = chat)
        var dismissed = 0
        var finds = 0
        var offered by mutableStateOf(true)
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") { PocketBackdrop {
            ConversationPanel(state, (compose.activity.application as PocketApplication).repository, null, { dismissed++ }, null,
                onFind = if (offered) ({ finds++ }) else null)
        } } } }
        // Offline too: what the phone holds is looked through on the phone.
        compose.onNodeWithTag("conversation-menu-find").assertIsDisplayed().assertIsEnabled().assert(hasText("在对话中查找"))
        val find = compose.onNodeWithTag("conversation-menu-find").fetchSemanticsNode().boundsInRoot
        assertTrue("among the ways to look at the conversation, above its files",
            find.top < compose.onNode(hasText("项目文件")).fetchSemanticsNode().boundsInRoot.top)
        compose.onNodeWithTag("conversation-menu-find").performClick()
        compose.runOnIdle { assertEquals(1 to 1, dismissed to finds) }
        compose.runOnIdle { offered = false }
        compose.waitForIdle()
        assertFalse(exists("conversation-menu-find"))
    }
}
