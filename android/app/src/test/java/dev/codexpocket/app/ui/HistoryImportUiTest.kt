package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.runtime.*
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import dev.codexpocket.wire.WireException
import kotlinx.coroutines.CompletableDeferred
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Bringing in the sessions an agent kept of its own: the page lists them as the computer gives them, narrowed by how
 * recent, by project and by words; those chosen are brought in one after another, and what came of it is said.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
class HistoryImportUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val now = System.currentTimeMillis() / 1000
    private val state = PocketState(initialized = true, paired = true, online = true, computerId = "pc", computerName = "工作电脑",
        capabilities = setOf(AgentsCapability, HistoryImportCapability),
        agents = listOf(AgentInfo("claude", "Claude Code", installed = true, online = true), AgentInfo("gemini", "Gemini CLI", installed = true, online = false)))
    private val sessions = listOf(
        HistorySession("today", "D:/work/blog", "写博客", now - 600),
        HistorySession("week", "D:/work/shop", "修复登录页", now - 3 * 86_400),
        HistorySession("old", "D:/work/shop", "", now - 60 * 86_400),
        HistorySession("member", "D:/work/shop", "前端的活", now - 60, "t-9", "书架", "前端"))

    private fun page(actions: HistoryImportActions, agent: String = "claude", closed: () -> Unit = {}) {
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            CompositionLocalProvider(LocalPocketGlass provides false) { HistoryImportPage(state, agent, actions, closed) }
        } } }
        compose.waitForIdle()
    }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
    private fun said(text: String) = compose.onAllNodesWithText(text, substring = true, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    @Test fun theSessionsAreNarrowedDownAndThoseChosenAreBroughtInOneAfterAnother() {
        val asked = mutableListOf<Pair<String, String?>>()
        val brought = mutableListOf<String>()
        var refreshed = 0
        val actions = HistoryImportActions(
            list = { agent, cursor -> asked += agent to cursor; HistoryPage(agent, if (brought.isEmpty()) sessions else sessions.map { if (it.sessionId in brought) it.copy(threadId = "t-" + it.sessionId) else it }, null, "claude-store") },
            import = { _, session -> if (session.sessionId == "old") throw WireException("rejected", "no"); brought += session.sessionId; "t-" + session.sessionId },
            explain = { "电脑未接受" }, refresh = { refreshed++ }, open = {})
        page(actions)
        assertEquals(listOf("claude" to null), asked)
        // Those here already are left out until asked for; one with no title says so.
        assertTrue(exists("history-session:today")); assertTrue(exists("history-session:week")); assertTrue(exists("history-session:old"))
        assertFalse(exists("history-session:member")); assertTrue(said("未命名会话"))
        compose.onNodeWithTag("history-show-here", useUnmergedTree = true).performClick(); compose.waitForIdle()
        assertTrue(exists("history-session:member")); assertTrue(said("小组成员 前端")); assertTrue(said("未导入"))
        compose.onNodeWithTag("history-show-here", useUnmergedTree = true).performClick(); compose.waitForIdle()
        // How recent, then which project, then words.
        compose.onNodeWithTag("history-span:Week", useUnmergedTree = true).performClick(); compose.waitForIdle()
        assertFalse(exists("history-session:old")); assertTrue(exists("history-session:week"))
        compose.onNodeWithTag("history-span:All", useUnmergedTree = true).performClick()
        compose.onNodeWithTag("history-project:d:/work/shop", useUnmergedTree = true).performClick(); compose.waitForIdle()
        assertFalse(exists("history-session:today")); assertTrue(exists("history-session:old"))
        // All of what is shown is chosen, and brought in one after another: one that fails is said with why.
        compose.onNodeWithTag("history-select-all", useUnmergedTree = true).performClick(); compose.waitForIdle()
        assertTrue(said("导入 2 个会话"))
        compose.onNodeWithTag("history-submit", useUnmergedTree = true).performClick(); compose.waitForIdle()
        compose.waitUntil(5_000) { said("已导入 1 个会话") }
        assertEquals(listOf("week"), brought)
        assertTrue(said("1 个没有导入：电脑未接受"))
        assertEquals(1, refreshed)
        // Read again afterwards: the one brought in is here now, and left out.
        assertEquals(2, asked.size)
        assertFalse(exists("history-session:week"))
        assertTrue(said("选择要导入的会话"))
    }

    @Test fun anAgentThatKeepsNoSessionsToListSaysSoAndAnotherCanBeLookedThrough() {
        val gate = CompletableDeferred<Unit>()
        val actions = HistoryImportActions(
            list = { agent, _ -> if (agent == "gemini") throw WireException("unsupported", "no") else { gate.await(); HistoryPage(agent, sessions.take(1), "next", "s") } },
            import = { _, _ -> "t" }, explain = { "x" }, refresh = {}, open = {})
        page(actions, agent = "gemini")
        compose.waitUntil(5_000) { said("没有提供可导入的历史会话") }
        assertTrue(exists("history-agents"))
        compose.onNodeWithTag("history-agent:claude", useUnmergedTree = true).performClick(); compose.waitForIdle()
        assertTrue(said("正在读取"))
        gate.complete(Unit)
        compose.waitUntil(5_000) { exists("history-session:today") }
        // A computer with more to give offers it.
        assertTrue(exists("history-more"))
    }

    @Test fun aSessionHereAlreadyIsOpenedRatherThanChosen() {
        var opened: ThreadKey? = null
        val actions = HistoryImportActions(list = { agent, _ -> HistoryPage(agent, sessions, null, "claude-store") }, import = { _, _ -> "t" },
            explain = { "x" }, refresh = {}, open = { opened = it })
        page(actions)
        compose.onNodeWithTag("history-show-here", useUnmergedTree = true).performClick(); compose.waitForIdle()
        compose.onNodeWithTag("history-session:member", useUnmergedTree = true).performClick(); compose.waitForIdle()
        assertEquals(ThreadKey("pc", "claude-store", "t-9"), opened)
    }
}
