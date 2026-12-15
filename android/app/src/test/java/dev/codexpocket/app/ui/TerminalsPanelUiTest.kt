package dev.codexpocket.app.ui

import android.graphics.Bitmap
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The capsule above the composer and the panel behind it: what is running, what it prints, and stopping it on purpose. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class TerminalsPanelUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val key = ThreadKey("computer", "store", "thread")
    private val chat = ChatEntity(key, "runtime", "desktop", "商店", "", "D:\\work\\shop", 0, "idle", conflict = false, archived = false)
    private val runtime = RuntimeInfo("runtime", "desktop", "0.174.0", "store", true, setOf("thread"),
        setOf(ConversationTerminals.LIST, ConversationTerminals.STOP))
    private fun row(id: String, process: String, command: String, output: String) = TimelineItem.from("t1", buildJsonObject {
        put("id", id); put("type", "commandExecution"); put("command", command); put("cwd", "D:\\work\\shop")
        put("status", "inProgress"); put("processId", process); put("aggregatedOutput", output)
    }, complete = false)
    private val server = row("server", "3", "npm run dev", "> shop@0.1.0 dev\n> vite\n\n  VITE v6.0.3  ready in 412 ms\n\n  ➜  Local:   http://localhost:5173/\n")
    private val watcher = row("watch", "4", "cargo watch -x test", "[Running 'cargo test']\ntest result: ok. 12 passed\n")
    private fun state(listed: List<RunningTerminal>, supported: Boolean? = true, stopping: Set<String> = emptySet(), online: Boolean = true) = PocketState(
        online = online, runtimes = listOf(runtime), selected = chat,
        timeline = NativeTimeline(listOf(server, watcher).associateBy { it.key }, completedTurns = setOf("t1")),
        terminals = TerminalsState(key, listed, supported, stopping, readAt = 50_000, seenAt = listed.associate { it.processId to 1_000L }))
    private val both = listOf(RunningTerminal("3", "server", "npm run dev", "D:\\work\\shop", 2.0, 181_234, true),
        RunningTerminal("4", "watch", "cargo watch -x test", "D:\\work\\shop", 0.0, 20_480, true))

    private fun show(content: @Composable () -> Unit) {
        compose.activity.runOnUiThread { compose.activity.setContent {
            PocketTheme("light") { CompositionLocalProvider(LocalPocketGlass provides false,
                LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) { PocketOverlayHost { content() } } }
        } }
        compose.waitForIdle()
    }
    private fun capture(name: String) = compose.runOnIdle {
        val view = compose.activity.window.decorView
        val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        view.draw(android.graphics.Canvas(bitmap))
        java.io.File("build/reports/terminals/$name.png").also { it.parentFile.mkdirs() }.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
    }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()

    @Test fun eachTerminalShowsItsCommandItsLastOutputAndWhatItUses() {
        val previews = mutableListOf<Int>()
        show { TerminalsSheet(state(both), onStop = {}, onDismiss = {}, onPreview = { previews += it }) }
        compose.onNodeWithText("运行中的终端").assertIsDisplayed()
        compose.onNodeWithText("2 个 · 留在电脑上继续运行").assertIsDisplayed()
        compose.onNodeWithText("npm run dev").assertIsDisplayed()
        compose.onNodeWithText("cargo watch -x test").assertIsDisplayed()
        compose.onNodeWithText("➜  Local:   http://localhost:5173/", substring = true).assertExists()
        compose.onNodeWithText("177 MB").assertExists()
        compose.onAllNodesWithText("· work/shop").assertCountEquals(2)
        // The server's own address is one tap from being looked at.
        compose.onNodeWithTag("terminal-preview-5173").performClick()
        assertEquals(listOf(5173), previews)
        capture("panel")
    }

    private fun frames(count: Int) = repeat(count) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }

    @Test fun stoppingTakesTwoTapsAndOnlyNamesTheTerminalThatWasTapped() {
        val stopped = mutableListOf<String>()
        show { TerminalsSheet(state(both), onStop = { stopped += it }, onDismiss = {}) }
        // The offer to confirm is withdrawn after a few seconds, so the clock is stepped by hand.
        compose.mainClock.autoAdvance = false
        frames(40)
        compose.onNodeWithTag("terminal-stop-3").performClick()
        frames(30)
        assertTrue(stopped.isEmpty())
        compose.onNodeWithText("再点一次停止").assertIsDisplayed()
        compose.onNodeWithTag("terminal-stop-3").performClick()
        frames(30)
        assertEquals(listOf("3"), stopped)
        // Asked once and left alone, the offer goes away by itself: a tap long afterwards starts over.
        compose.onNodeWithTag("terminal-stop-3").performClick()
        frames(300)
        compose.onNodeWithTag("terminal-stop-3").performClick()
        frames(30)
        assertEquals(listOf("3"), stopped)
        compose.onNodeWithText("再点一次停止").assertIsDisplayed()
    }

    @Test fun aTerminalBeingStoppedSaysSoAndCannotBeStoppedTwice() {
        show { TerminalsSheet(state(both, stopping = setOf("3")), onStop = {}, onDismiss = {}) }
        compose.onNodeWithText("正在停止").assertIsDisplayed()
        assertFalse(exists("terminal-stop-3")); assertTrue(exists("terminal-stop-4"))
    }

    @Test fun whatOnlyTheConversationShowsIsSaidToBeUncertainAndIsNotStopped() {
        show { TerminalsSheet(state(emptyList(), supported = false), onStop = {}, onDismiss = {}) }
        compose.onNodeWithText("按对话记录 · 可能已经结束").assertIsDisplayed()
        compose.onAllNodesWithText("可能仍在运行").assertCountEquals(2)
        assertFalse(exists("terminal-stop-3")); assertFalse(exists("terminal-stop-4"))
    }

    @Test fun offlineNothingCanBeStoppedAndNothingRunningIsSaidPlainly() {
        show { TerminalsSheet(state(both, online = false), onStop = {}, onDismiss = {}) }
        assertFalse(exists("terminal-stop-3"))
        show { TerminalsSheet(state(emptyList()), onStop = {}, onDismiss = {}) }
        compose.onNodeWithTag("terminals-empty").assertIsDisplayed()
        compose.onNodeWithText("没有在运行的终端").assertIsDisplayed()
    }

    @Test fun theCapsuleCountsWhatIsRunningAndLeavesWhenNothingIs() {
        var count by mutableIntStateOf(2)
        var opened = 0
        show { Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { TerminalsCapsuleSlot(count) { opened++ } } }
        compose.onNodeWithContentDescription("2 个终端在运行").assertIsDisplayed().performClick()
        assertEquals(1, opened)
        capture("capsule")
        count = 0
        compose.waitUntil(5_000) { !exists("terminals-capsule") }
    }
}
