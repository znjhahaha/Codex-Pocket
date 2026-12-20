package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.material3.Surface
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import androidx.room.Room
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import kotlinx.coroutines.*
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

/** What a conversation says to a reader who comes back to it, in the real chat screen over an unpaired, in-memory repository. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
class ConversationRecapUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private lateinit var repo: PocketRepository
    private lateinit var db: PocketDatabase
    private val key = ThreadKey("fixture", "store", "chat")
    private var timeline by mutableStateOf(NativeTimeline())
    private var opened by mutableIntStateOf(0)
    private var connected by mutableStateOf(false)
    private val minute = 60_000L

    private fun asked(turn: Int) = TimelineItem.from("turn-$turn", buildJsonObject {
        put("id", "user"); put("type", "userMessage"); put("content", buildJsonArray { add(buildJsonObject { put("type", "text"); put("text", "Question $turn") }) })
    }, true)
    private fun ran(turn: Int, exit: Int = 0) = TimelineItem.from("turn-$turn", buildJsonObject {
        put("id", "command"); put("type", "commandExecution"); put("command", "npm test"); put("aggregatedOutput", "ok"); put("exitCode", exit); put("status", "completed")
    }, true)
    private fun edit(turn: Int, vararg paths: String) = TimelineItem.from("turn-$turn", buildJsonObject {
        put("id", "edit"); put("type", "fileChange"); put("status", "completed")
        put("changes", buildJsonArray { paths.forEach { add(buildJsonObject { put("path", it); put("diff", "@@ -1 +1 @@\n-a\n+b") }) } })
    }, true)
    private fun said(turn: Int) = TimelineItem.from("turn-$turn", buildJsonObject { put("id", "answer"); put("type", "agentMessage"); put("text", "Recorded answer $turn\n".repeat(6)) }, true)

    /** Five turns the reader has seen, then two that finished and one still running. */
    private val seen = (0 until 5).flatMap { listOf(asked(it), ran(it), said(it)) }
    private val since = listOf(asked(5), edit(5, "src/a.kt", "src/b.kt"), ran(5), said(5), asked(6), edit(6, "src/a.kt", "docs/c.md"), ran(6), said(6),
        asked(7), ran(7, exit = 1), edit(7, "build/d.txt"))
    private fun conversation(items: List<TimelineItem>, active: String? = null): NativeTimeline {
        val turns = items.map { it.turnId }.distinct()
        return NativeTimeline(items.associateByTo(linkedMapOf()) { it.key }, activeTurn = active, completedTurns = turns.filter { it != active }.toSet(),
            turns = turns.associateWith { NativeTurnInfo(it, status = if (it == active) "inProgress" else "completed") })
    }
    private val left = conversation(seen)
    private val back = conversation(seen + since, active = "turn-7")

    /** The conversation as it is [shown], to a reader who last looked [minutes] ago, when it held what [from] holds; null for one who never has. */
    private fun content(minutes: Long?, shown: NativeTimeline, from: NativeTimeline = left) = runBlocking {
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
        repo.select(chat).join()
        minutes?.let { repo.keepRecap(key, RecapRecord(System.currentTimeMillis() - it * minute - 5_000, ConversationRecaps.mark(from))) }
        timeline = shown
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") {
                CompositionLocalProvider(LocalPocketGlass provides false, LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) {
                    Surface { ProvideMarkdownRendering {
                        val current = repo.state.collectAsState().value
                        // Leaving the conversation and opening it again is a new screen over the same repository.
                        key(opened) {
                            ChatScreen(current.copy(timeline = timeline, conversationCached = true, online = connected,
                                conversationLoadState = if (connected) ConversationLoadState.Ready else current.conversationLoadState,
                                busy = false, error = null), repo, {}, {}, {},
                                header = { Spacer(Modifier.height(48.dp)) })
                        }
                    } }
                }
            }
        } }
        compose.waitForIdle()
        // Rows are projected off the main thread and shown once their layout has come to rest.
        compose.waitUntil(10_000) { scroll().maxValue() > 20f }
        repeat(80) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
    }

    @After fun close() = runBlocking<Unit> {
        if (::repo.isInitialized) {
            val field = PocketRepository::class.java.getDeclaredField("scope").apply { isAccessible = true }
            (field.get(repo) as CoroutineScope).coroutineContext[Job]!!.cancelAndJoin()
        }
        if (::db.isInitialized) db.close()
    }

    private fun scroll() = compose.onNodeWithTag("chat-transcript").fetchSemanticsNode().config[SemanticsProperties.VerticalScrollAxisRange]
    private fun shown(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty() &&
        runCatching { compose.onNodeWithTag(tag).assertIsDisplayed() }.isSuccess
    private fun told() = compose.onAllNodesWithTag("conversation-recap").fetchSemanticsNodes().isNotEmpty()
    private fun frames(count: Int = 40) = repeat(count) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }

    @Test fun comingBackAfterALongAbsenceTellsWhatHappenedAndMovesNothing() {
        content(42, back)
        compose.waitUntil(10_000) { told() }
        compose.onNodeWithText("你离开的 42 分钟").assertIsDisplayed()
        compose.onNodeWithText("改了 4 个文件").assertIsDisplayed()
        compose.onNodeWithText("运行了 3 条命令，1 条失败").assertIsDisplayed()
        compose.onNodeWithText("完成 2 轮，最后一轮仍在进行").assertIsDisplayed()
        compose.onNodeWithTag("conversation-recap-paths").assertDoesNotExist()
        val at = scroll().value()
        compose.onNodeWithTag("conversation-recap-files").performClick()
        frames()
        // Each path once, in the order it was first changed; the same paths are in the transcript's own cards too.
        for (path in listOf("src/a.kt", "src/b.kt", "docs/c.md", "build/d.txt"))
            compose.onNode(hasText(path) and hasAnyAncestor(hasTestTag("conversation-recap-paths"))).assertIsDisplayed()
        compose.onNodeWithTag("conversation-recap-files").performClick()
        frames()
        compose.onNodeWithTag("conversation-recap-paths").assertDoesNotExist()
        assertEquals("the transcript stays where it was", at, scroll().value(), .5f)
        assertEquals(ConversationRecaps.mark(left), repo.recap(key)?.span?.from)
    }

    @Test fun aFirstLookSaysNothingAndIsRemembered() {
        content(null, back)
        assertFalse(told())
        val record = repo.recap(key)
        assertEquals(ConversationRecaps.mark(back), record?.seen)
        assertNull(record?.span)
    }

    @Test fun aShortAbsenceSaysNothing() {
        content(1, back)
        assertFalse(told())
        assertNull(repo.recap(key)?.span)
    }

    @Test fun sittingInTheConversationWhileItRunsSaysNothing() {
        content(0, left)
        assertFalse(told())
        compose.runOnIdle { timeline = back }
        frames()
        compose.mainClock.advanceTimeBy(60_000)
        frames()
        assertFalse("what happens in front of the reader is not an absence", told())
        // Leaving writes down what was on record, so the next absence begins there.
        compose.runOnIdle { opened++ }
        frames(80)
        assertFalse(told())
        assertEquals(ConversationRecaps.mark(back), repo.recap(key)?.seen)
    }

    @Test fun fromHereGoesToTheFirstRowNotSeenAndPutsTheCardAway() {
        content(42, back)
        compose.waitUntil(10_000) { told() }
        val first = "transcript-row:${asked(5).key}"
        assertFalse("the conversation opens at its end, with the new part above it", shown(first))
        compose.onNodeWithTag("conversation-recap-jump").performClick()
        frames()
        val row = compose.onNodeWithTag(first).assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val room = compose.onNodeWithTag("chat-transcript").fetchSemanticsNode().boundsInRoot
        assertTrue("the first row not seen is at the head of the transcript: $row in $room", row.top < room.top + room.height * .25f)
        assertFalse(told())
        assertNull(repo.recap(key)?.span)
        compose.waitUntil(5_000) { repo.state.value.draft?.followEnd == false }
    }

    @Test fun putAwayItStaysAwayButLeftAloneItIsStillThereNextTime() {
        content(42, back)
        compose.waitUntil(10_000) { told() }
        compose.runOnIdle { opened++ }
        frames(80)
        compose.waitUntil(10_000) { told() }
        compose.onNodeWithTag("conversation-recap-dismiss").performClick()
        frames()
        assertFalse(told())
        assertNull(repo.recap(key)?.span)
        compose.runOnIdle { opened++ }
        frames(80)
        assertFalse("put away, it does not come back for that absence", told())
    }

    @Test fun readingThroughTheNewPartPutsItAway() {
        content(42, back)
        compose.waitUntil(10_000) { told() }
        val transcript = compose.onNodeWithTag("chat-transcript")
        transcript.performTouchInput { swipeDown() }
        compose.waitUntil(5_000) { repo.state.value.draft?.followEnd == false }
        transcript.performScrollToNode(hasTestTag("transcript-row:${asked(5).key}"))
        frames()
        assertTrue("having the beginning in view is not having read to the end", told())
        repeat(12) { transcript.performSemanticsAction(androidx.compose.ui.semantics.SemanticsActions.ScrollBy) { it(0f, 4_000f) }; frames(20) }
        compose.waitUntil(5_000) { !told() }
        assertNull(repo.recap(key)?.span)
    }

    @Test fun onceReadAgainWithNothingNewTheAbsenceIsOverAndLaterWorkIsWatchedNotMissed() {
        connected = true
        content(42, left)
        assertFalse(told())
        compose.mainClock.advanceTimeBy(RecapSettleMillis + 500)
        frames()
        compose.runOnIdle { timeline = back }
        frames()
        assertFalse(told())
        assertNull(repo.recap(key)?.span)
    }

    @Test fun onceReadAgainTheAbsenceIsClosedAndWhatIsWatchedAfterwardsIsNotCounted() {
        connected = true
        content(42, back)
        compose.waitUntil(10_000) { told() }
        compose.mainClock.advanceTimeBy(RecapSettleMillis + 500)
        frames()
        assertEquals(since.last().key, repo.recap(key)?.span?.until)
        val more = TimelineItem.from("turn-7", buildJsonObject { put("id", "more"); put("type", "commandExecution"); put("command", "ls"); put("exitCode", 2) }, true)
        compose.runOnIdle { timeline = conversation(seen + since + more, active = "turn-7") }
        frames()
        compose.onNodeWithText("运行了 3 条命令，1 条失败").assertIsDisplayed()
    }
}
