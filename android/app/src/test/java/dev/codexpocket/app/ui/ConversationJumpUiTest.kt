package dev.codexpocket.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.material3.Surface
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import androidx.room.Room
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.flow.first
import kotlinx.serialization.json.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowToast

/**
 * Going to a message in the real chat screen, from a search and from the find bar, over an unpaired, in-memory
 * repository that holds the conversation as the phone kept it.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ConversationJumpUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private lateinit var repo: PocketRepository
    private lateinit var db: PocketDatabase
    private lateinit var view: android.view.View
    private val key = ThreadKey("fixture", "store", "chat")
    private val find = ConversationFindState()
    private var frozen by mutableStateOf<PocketState?>(null)
    private val reads = ScreenReads()

    /** A read made directly by ChatScreen, outside its lazy rows and chrome subcompositions. */
    private class ScreenReads : AbstractList<PendingApproval>() {
        var compositions = 0
        override val size = 0
        override fun get(index: Int): PendingApproval = throw IndexOutOfBoundsException()
        override fun iterator(): Iterator<PendingApproval> {
            if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper() &&
                Thread.currentThread().stackTrace.any { it.className == "dev.codexpocket.app.ui.ChatScreenKt" && it.methodName == "ChatScreen" }) compositions++
            return emptyList<PendingApproval>().iterator()
        }
    }

    private fun asked(turn: Int, text: String = "Question $turn") = TimelineItem.from("turn-$turn", buildJsonObject {
        put("id", "user"); put("type", "userMessage"); put("content", buildJsonArray { add(buildJsonObject { put("type", "text"); put("text", text) }) })
    }, true)
    private fun said(turn: Int, text: String = "Recorded answer $turn\n".repeat(6)) =
        TimelineItem.from("turn-$turn", buildJsonObject { put("id", "answer"); put("type", "agentMessage"); put("text", text) }, true)
    /** Sixteen turns, a few of them on screen at a time. The answer of the third says "needle", and so does the question of the twelfth. */
    private val held = (0 until 16).flatMap { listOf(if (it == 11) asked(it, "Where did the Needle go?") else asked(it),
        if (it == 2) said(it, "The needle is in the hay.\n" + "More of the answer\n".repeat(5)) else said(it)) }
    private val early = said(2).key
    private val late = asked(11).key

    private fun content() = contentAfter { }
    /** The conversation's page, composed after [before] has been done to the repository that holds the conversation. */
    private fun contentAfter(before: () -> Unit) = runBlocking {
        db = Room.inMemoryDatabaseBuilder(compose.activity, PocketDatabase::class.java).build()
        val storage = object : PairingStorage {
            override fun load(): PairedComputer? = null
            override fun save(pair: PairedComputer) = Unit
            override fun forget() = Unit
        }
        repo = PocketRepository(compose.activity, pairStore = storage, db = db, networkAvailable = emptyFlow())
        withTimeout(5_000) { repo.state.first { it.initialized } }
        val chat = ChatEntity(key, "runtime", "desktop", "Fixture", "", "", 0, "idle", false)
        db.dao().putChat(chat)
        // What the phone kept of the conversation: the repository holds it, as it does one opened without a connection.
        db.dao().putItems(held.mapIndexed { index, item -> ItemEntity.from(key, item, index.toLong()) })
        repo.select(chat).join()
        assertEquals(held.map { it.key }, repo.state.value.timeline.items.keys.toList())
        before()
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") {
                view = LocalView.current
                CompositionLocalProvider(LocalPocketGlass provides false, LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) {
                    Surface { ProvideMarkdownRendering {
                        val current = frozen ?: repo.state.collectAsState().value
                        ChatScreen(current.copy(conversationCached = true, busy = false, error = null, approvals = reads), repo, {}, {}, {}, find = find,
                            header = { Spacer(Modifier.height(48.dp)) })
                    } }
                }
            }
        } }
        compose.waitForIdle()
        // Rows are projected off the main thread and shown once their layout has come to rest.
        compose.waitUntil(10_000) { scroll().maxValue() > 20f }
        frames(80)
    }

    @After fun close() = runBlocking<Unit> {
        if (::repo.isInitialized) {
            val field = PocketRepository::class.java.getDeclaredField("scope").apply { isAccessible = true }
            (field.get(repo) as CoroutineScope).coroutineContext[Job]!!.cancelAndJoin()
        }
        if (::db.isInitialized) db.close()
    }

    /** A search names a message: what `openContentMatch` leaves for the conversation's page, without the computer it needs to be paired with. */
    private fun search(jump: ConversationJump) {
        val field = PocketRepository::class.java.getDeclaredField("_conversationJump").apply { isAccessible = true }
        @Suppress("UNCHECKED_CAST") val pending = field.get(repo) as MutableStateFlow<ConversationJump?>
        pending.value = jump
    }
    private fun scroll() = compose.onNodeWithTag("chat-transcript").fetchSemanticsNode().config[SemanticsProperties.VerticalScrollAxisRange]
    private fun frames(count: Int = 40) = repeat(count) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
    private fun row(item: String) = "transcript-row:$item"
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun shown(tag: String) = exists(tag) && runCatching { compose.onNodeWithTag(tag).assertIsDisplayed() }.isSuccess
    private fun bounds(tag: String): Rect = compose.onNodeWithTag(tag).fetchSemanticsNode().boundsInRoot
    private fun room(): Rect = bounds("chat-transcript")
    /** The colour beside a row, in the margin its mark reaches into and nothing else is drawn in. */
    private fun beside(tag: String): Int = bounds(tag).let { at ->
        compose.runOnIdle {
            val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            bitmap.getPixel((at.left - 12f).toInt(), at.center.y.toInt()).also { bitmap.recycle() }
        }
    }
    private fun atHead(tag: String) = bounds(tag).let { it.top >= room().top && it.top < room().top + room().height * .3f }
    private fun count(text: String) = compose.waitUntil(5_000) {
        compose.onAllNodes(hasTestTag("conversation-find-count") and hasText(text)).fetchSemanticsNodes().isNotEmpty()
    }

    @Test fun aMessageASearchFoundIsGoneToMarkedForAMomentAndTheJumpLetGo() {
        content()
        assertFalse("the conversation opens at its end", shown(row(early)))
        val next = row(asked(3).key)
        // The mark is timed in frames: they are stepped by hand from here, so that it is seen and seen to go.
        compose.mainClock.autoAdvance = false
        search(ConversationJump(key, "assistant", "needle", "turn-2", "answer", 1))
        var marked = false
        repeat(120) { if (!marked) { frames(1); marked = shown(row(early)) && shown(next) && beside(row(early)) != beside(next) } }
        assertTrue("the row is in view and tinted, the one after it is not", marked)
        assertTrue("at the head of the transcript: ${bounds(row(early))} in ${room()}", atHead(row(early)))
        assertNull("the jump is let go", repo.conversationJump.value)
        frames(((TranscriptMarkMillis + 400) / 16).toInt())
        assertEquals("the tint has gone", beside(next), beside(row(early)))
        assertTrue("and the row has not moved", atHead(row(early)))
        compose.mainClock.autoAdvance = true
        compose.waitUntil(5_000) { repo.state.value.draft?.followEnd == false }
        assertNull(ShadowToast.getLatestToast())
    }

    @Test fun aConversationOpenedFromASearchComesToTheMessageOnceItsRowsAreThere() {
        // As a search leaves it: the jump is there before the conversation's page is.
        contentAfter { search(ConversationJump(key, "user", "needle", "turn-11", "item_3", 1)) }
        compose.waitUntil(5_000) { repo.conversationJump.value == null }
        frames()
        // The saved history names the turn's items otherwise than the runtime does: the turn and the words say which message it is.
        assertTrue(shown(row(late)))
        assertTrue("at the head of the transcript: ${bounds(row(late))} in ${room()}", atHead(row(late)))
        compose.waitUntil(5_000) { repo.state.value.draft?.followEnd == false }
    }

    @Test fun aMessageThePhoneDoesNotHoldIsSaidSoAndNothingMoves() {
        content()
        val at = scroll().value()
        search(ConversationJump(key, "assistant", "zebra", "turn-99", "gone", 2))
        compose.waitUntil(5_000) { repo.conversationJump.value == null }
        frames()
        assertEquals("没有找到这条消息", ShadowToast.getTextOfLatestToast())
        assertEquals(at, scroll().value(), .5f)
        assertNotEquals("the end is still followed", false, repo.state.value.draft?.followEnd)
    }

    @Test fun aJumpForAnotherConversationIsLeftForThatConversation() {
        content()
        val other = ConversationJump(ThreadKey("fixture", "store", "other"), "assistant", "needle", "turn-2", "answer", 3)
        val at = scroll().value()
        search(other)
        frames(80)
        assertEquals(other, repo.conversationJump.value)
        assertNull(ShadowToast.getLatestToast())
        assertEquals(at, scroll().value(), .5f)
    }

    @Test fun typingInTheFindBarDoesNotComposeTheWholeChatAgain() {
        content()
        compose.runOnIdle { find.open() }
        compose.waitUntil(5_000) { exists("conversation-find-bar") }
        frames()
        // What the repository publishes meanwhile is not what is being measured.
        compose.runOnIdle { frozen = repo.state.value }
        compose.onNodeWithTag("conversation-find-field").performTextReplacement("ze")
        count("无结果")
        frames()
        compose.runOnIdle {
            assertTrue("the probe sees the real ChatScreen being composed", reads.compositions > 0)
            reads.compositions = 0
        }
        for (text in listOf("zeb", "zebr", "zebra", "zebra ")) { compose.onNodeWithTag("conversation-find-field").performTextReplacement(text); frames(20) }
        count("无结果")
        compose.runOnIdle { assertEquals("what is typed and found is read by the bar alone", 0, reads.compositions) }
    }

    @Test fun findingInTheConversationGoesFromMatchToMatchClearOfTheBarAndStopsFollowingTheEnd() {
        content()
        compose.runOnIdle { find.open() }
        compose.waitUntil(5_000) { exists("conversation-find-bar") }
        compose.onNodeWithTag("conversation-find-field").performTextReplacement("needle")
        // The reader is at the end and nothing further down says it: the nearest above is where the find begins.
        count("2/2")
        compose.waitUntil(5_000) { shown(row(late)) }
        frames()
        fun clear(item: String) = assertTrue("${bounds(row(item))} is clear of the bar ${bounds("conversation-find-bar")}",
            bounds(row(item)).top >= bounds("conversation-find-bar").bottom)
        clear(late)
        assertTrue(atHead(row(late)))
        compose.waitUntil(5_000) { repo.state.value.draft?.followEnd == false }
        compose.onNodeWithTag("conversation-find-previous").performClick()
        count("1/2")
        compose.waitUntil(5_000) { shown(row(early)) }
        frames()
        clear(early)
        // At the very head of the conversation there is nothing further to scroll to: the first row stands clear of the bar all the same.
        compose.onNodeWithTag("chat-transcript").performScrollToIndex(0)
        frames()
        clear(asked(0).key)
        compose.onNodeWithTag("conversation-find-next").performClick()
        count("2/2")
        compose.waitUntil(5_000) { shown(row(late)) }
        frames()
        val before = bounds(row(late))
        compose.onNodeWithTag("conversation-find-close").performClick()
        compose.waitUntil(5_000) { !exists("conversation-find-bar") }
        frames()
        assertEquals("closing leaves the rows where they were on screen", before.top, bounds(row(late)).top, 1f)
    }
}
