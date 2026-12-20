package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.PocketApplication
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.PocketLightColors
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Conversations that work together, on the page: the strip of those a conversation is linked to, what a tap on one
 * says, the sheet that hands a conversation on or gives a task, and where a conversation says it comes from.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class CollabUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private lateinit var view: android.view.View
    private val codexRuntime = RuntimeInfo("codex-rt", "cli", "0.172.0", "store", true, setOf("c"), setOf("thread/read", "turn/start", "thread/name/set", "thread/fork"))
    private val claudeRuntime = RuntimeInfo("claude-rt", "cli", "unknown", "claude-store", true, setOf("a"), setOf("thread/start", "thread/read", "thread/resume",
        "thread/name/set", "turn/start", "turn/interrupt"), role = "agentHost", agent = "claude", agentName = "Claude Code")
    private val ours = ChatEntity(ThreadKey("pc", "store", "c"), "codex-rt", "cli", "修复登录页", "", "D:/work", 0, "idle", false)
    private val theirs = ChatEntity(ThreadKey("pc", "claude-store", "a"), "claude-rt", "cli", "修复登录页", "", "D:/work", 0, "idle", false, agent = "claude")
    private val codexEnd = CollabEnd("store", "c", "codex", "Codex", "修复登录页")
    private val claudeEnd = CollabEnd("claude-store", "a", "claude", "Claude Code", "修复登录页")
    private fun link(id: String, kind: String = "handoff", status: String = "running", result: String? = null, error: String? = null, to: CollabEnd = claudeEnd, by: String = "user") =
        CollabLink(id, kind, by, codexEnd, to, "把测试补完", status, "t1", result, error, 10, 10)
    private fun state(chat: ChatEntity, capabilities: Set<String> = setOf(AgentsCapability, CollabCapability, AgentStopCapability)) = PocketState(initialized = true, paired = true,
        online = true, computerId = "pc", computerName = "工作电脑", runtimes = listOf(codexRuntime, claudeRuntime), capabilities = capabilities, chats = listOf(ours, theirs),
        selected = chat, conversationLoadState = ConversationLoadState.Ready, draft = DraftEntity(chat.key),
        agents = listOf(AgentInfo("claude", "Claude Code", installed = true, online = true, runtimeId = "claude-rt", configStoreId = "claude-store"),
            AgentInfo("gemini", "Gemini CLI", installed = true, online = false), AgentInfo("goose", "Goose", installed = false, online = false)))

    private fun content(block: @Composable () -> Unit) {
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            view = LocalView.current
            CompositionLocalProvider(LocalPocketGlass provides false, LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false)) {
                PocketBackdrop { Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomCenter) { block() } }
            }
        } } }
        compose.waitForIdle()
    }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
    private fun said(text: String) = compose.onAllNodesWithText(text, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
    private fun painted(tag: String, color: Int): Int {
        val b = compose.onNodeWithTag(tag, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        return compose.runOnIdle {
            val bitmap = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            val width = b.right.toInt() - b.left.toInt(); val height = b.bottom.toInt() - b.top.toInt()
            IntArray(width * height).also { bitmap.getPixels(it, 0, width, b.left.toInt(), b.top.toInt(), width, height); bitmap.recycle() }.count { it == color }
        }
    }

    @Test fun aLinkReadsFromTheConversationItIsShownInAndSaysHowTheFarEndStands() {
        assertEquals("交给 Claude Code", collabLabel(link("l"), ours)); assertEquals("接自 Codex", collabLabel(link("l"), theirs))
        assertEquals("派给 Claude Code", collabLabel(link("l", "delegate"), ours)); assertEquals("Codex 派来的任务", collabLabel(link("l", "delegate"), theirs))
        assertEquals(claudeEnd, collabOther(link("l"), ours)); assertEquals(codexEnd, collabOther(link("l"), theirs))
        assertEquals(listOf("正在开始", "进行中", "等你确认", "已完成", "已停止", "没有完成"),
            listOf("starting", "running", "waiting", "completed", "interrupted", "failed").map { collabStatus(link("l", status = it)) })
        assertNull(collabFailure(link("l")))
        assertEquals("电脑上未安装 Claude Code", collabFailure(link("l", error = "agent_not_installed")))
        assertEquals("Claude Code 还没有登录，请先在电脑上登录", collabFailure(link("l", error = "agent_auth_required")))
        assertEquals("这条对话里还没有可以交接的内容", collabFailure(link("l", error = "rejected")))
        assertEquals("电脑没有接受这次请求", collabFailure(link("l", "delegate", error = "rejected")))
        assertEquals("没能开始", collabFailure(link("l", error = "something_new")))
    }

    @Test fun theStripHasOneCapsuleForEachLinkedConversationLedByTheOtherAgentsMark() {
        val opened = mutableListOf<String>()
        var links by mutableStateOf(listOf(link("task", "delegate", "waiting"), link("handed")))
        content { CollabStrip(links, ours, onOpen = { opened += it.id }) }
        compose.onNodeWithTag("collab-chip:handed").assertIsDisplayed().assertHasClickAction().assertContentDescriptionEquals("交给 Claude Code")
        assertTrue("Claude's mark, in Claude's colour", painted("collab-chip:handed", AgentLooks.Claude.toArgb()) > 20)
        // One that waits on the reader says so in the caution colour.
        assertTrue(painted("collab-chip:task", PocketLightColors.warningSoft.toArgb()) > 400)
        assertEquals(0, painted("collab-chip:handed", PocketLightColors.warningSoft.toArgb()))
        compose.onNode(hasStateDescription("等你确认"), useUnmergedTree = true).assertExists()
        compose.onNode(hasStateDescription("进行中"), useUnmergedTree = true).assertExists()
        compose.onNodeWithTag("collab-chip:task").performClick()
        assertEquals(listOf("task"), opened)
        // Done, it is no longer in the caution colour; one that could not begin is said to have failed.
        compose.runOnIdle { links = listOf(link("task", "delegate", "completed", "找到了问题"), link("handed", status = "failed", error = "agent_auth_required")) }
        compose.waitForIdle()
        assertEquals(0, painted("collab-chip:task", PocketLightColors.warningSoft.toArgb()))
        assertTrue(painted("collab-chip:handed", PocketLightColors.dangerSoft.toArgb()) > 400)
        compose.onNode(hasStateDescription("已完成"), useUnmergedTree = true).assertExists()
        // From the other conversation the same link leads back.
        compose.runOnIdle { links = listOf(link("handed")) }
        content { CollabStrip(listOf(link("handed")), theirs, onOpen = { opened += "back:${it.id}" }) }
        compose.onNode(hasContentDescription("接自 Codex"), useUnmergedTree = true).assertExists()
    }

    @Test fun aTapOnALinkSaysWhatWasAskedAndWhatCameOfItAndLeadsToTheOtherConversation() {
        var shown by mutableStateOf(link("task", "delegate", "running"))
        val opened = mutableListOf<CollabEnd>(); val taken = mutableListOf<String>(); var dismissed = 0
        content { CollabDetailSheet(shown, ours, { dismissed++ }, { opened += it }, { taken += it }) }
        compose.onNodeWithTag("collab-detail").assertIsDisplayed()
        assertTrue(said("派给 Claude Code")); assertTrue(said("Codex")); assertTrue(said("Claude Code"))
        compose.onNodeWithTag("collab-detail-status", useUnmergedTree = true).assertExists()
        assertTrue(said("进行中"))
        compose.onNodeWithTag("collab-detail-note", useUnmergedTree = true).assertTextEquals("把测试补完")
        assertFalse("nothing to take back while it is under way", exists("collab-take-back")); assertFalse(exists("collab-detail-result"))
        compose.onNodeWithTag("collab-open").assertIsEnabled().performClick()
        assertEquals(listOf(claudeEnd), opened); assertEquals(1, dismissed)

        // Done: what it came to is shown, and can be taken back into the message being written here.
        compose.runOnIdle { shown = link("task", "delegate", "completed", "第 12 行没有返回错误。") }
        compose.waitForIdle()
        assertTrue(said("已完成"))
        compose.onNodeWithTag("collab-detail-result", useUnmergedTree = true).assertTextEquals("第 12 行没有返回错误。")
        compose.onNodeWithTag("collab-take-back").performScrollTo().performClick()
        assertEquals(listOf("第 12 行没有返回错误。"), taken)
        // A hand-over's answer is the other conversation's own: it is shown, and not taken back.
        compose.runOnIdle { shown = link("handed", "handoff", "completed", "测试补完了。") }
        compose.waitForIdle()
        assertTrue(said("最近的回答")); assertFalse(exists("collab-take-back"))
        // A task its agent gave by itself says so; one that waits says what for.
        compose.runOnIdle { shown = link("task", "delegate", "waiting", by = "agent") }
        compose.waitForIdle()
        assertTrue(said("Codex 自己派的")); assertTrue(said("Claude Code 在等你确认一步操作，打开那条对话处理。"))
        // One that could not be begun says why, and there is no conversation to open.
        compose.runOnIdle { shown = link("task", "delegate", "failed", error = "agent_not_installed", to = claudeEnd.copy(thread = "", store = "")) }
        compose.waitForIdle()
        compose.onNodeWithTag("collab-detail-failure", useUnmergedTree = true).assertTextEquals("电脑上未安装 Claude Code")
        compose.onNodeWithTag("collab-open").assertIsNotEnabled()
    }

    @Test fun theSheetHandsTheConversationOnOrGivesATaskToAnAgentTheComputerCanRun() {
        var s by mutableStateOf(state(ours))
        val asked = mutableListOf<Triple<String, String, String>>(); var dismissed = 0
        content { CollabSheet(s, "handoff", { dismissed++ }) { kind, agent, note -> asked += Triple(kind, agent, note) } }
        compose.onNodeWithTag("collab-sheet").assertIsDisplayed()
        assertTrue(said("交给其他 Agent"))
        // Codex and every agent that is installed, each by its own mark; the one this conversation is not with is chosen.
        compose.onNodeWithTag("collab-agent:codex").assertIsNotSelected()
        compose.onNodeWithTag("collab-agent:claude").assertIsSelected().assertTextContains("Claude Code").assertTextContains("运行中")
        compose.onNodeWithTag("collab-agent:gemini").assertIsNotSelected()
        assertFalse(exists("collab-agent:goose"))
        assertTrue(painted("collab-agent:claude", AgentLooks.Claude.toArgb()) > 60)
        // A hand-over needs no words of its own.
        compose.onNodeWithTag("collab-start").performScrollTo().assertIsEnabled().assertTextContains("交给 Claude Code").performClick()
        assertEquals(listOf(Triple("handoff", "claude", "")), asked)
        assertEquals("asked, the sheet is put away: the link on the page says the rest", 1, dismissed)
        // While the computer still begins an earlier one, nothing more can be asked.
        compose.runOnIdle { s = s.copy(collabPending = true) }
        compose.waitForIdle()
        compose.onNodeWithTag("collab-start").assertIsNotEnabled()
    }

    @Test fun aTaskNeedsSayingAndGoesToTheAgentChosen() {
        val s = state(theirs)
        val asked = mutableListOf<Triple<String, String, String>>()
        content { CollabSheet(s, "delegate", {}) { kind, agent, note -> asked += Triple(kind, agent, note) } }
        assertTrue(said("派一个任务"))
        // From a conversation with Claude, Codex is the one most likely meant.
        compose.onNodeWithTag("collab-agent:codex").assertIsSelected()
        compose.onNodeWithTag("collab-start").performScrollTo().assertIsNotEnabled()
        compose.onNodeWithTag("collab-agent:gemini").performScrollTo().performClick()
        compose.onNodeWithTag("collab-agent:gemini").assertIsSelected()
        compose.onNodeWithTag("collab-note").performScrollTo().performClick()
        compose.onNode(hasSetTextAction() and hasAnyAncestor(hasTestTag("collab-note")) or (hasTestTag("collab-note") and hasSetTextAction())).performTextInput("看看登录页为什么慢")
        compose.onNodeWithTag("collab-start").performScrollTo().assertIsEnabled().assertTextContains("派给 Gemini CLI").performClick()
        assertEquals(listOf(Triple("delegate", "gemini", "看看登录页为什么慢")), asked)
    }

    @Test fun aConversationSaysWhereItComesFromAboveTheMessageThatBeginsIt() {
        val context = PocketContext("handoff", "Codex", "codex", "修复登录页", "# The first request\n修复提交按钮")
        var shown by mutableStateOf(context)
        content { PocketContextCard(shown) }
        compose.onNodeWithTag("pocket-context").assertIsDisplayed().assertHasClickAction()
        assertTrue(said("接自 Codex")); assertTrue(said("修复登录页"))
        assertFalse("what was carried over is for the agent, and folded away", exists("pocket-context-body"))
        compose.onNodeWithTag("pocket-context").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("pocket-context-body", useUnmergedTree = true).assertTextEquals("# The first request\n修复提交按钮")
        assertTrue(said("带过去的内容"))
        // A task says who gave it, by that agent's mark.
        compose.runOnIdle { shown = PocketContext("task", "Claude Code", "claude", "发版", "") }
        compose.waitForIdle()
        assertTrue(said("Claude Code 派来的任务"))
        assertTrue(painted("pocket-context", AgentLooks.Claude.toArgb()) > 20)
    }

    @Test fun theConversationMenuOffersHandingOnAndGivingATaskWhereTheComputerLinksConversations() {
        var s by mutableStateOf(state(ours))
        val asked = mutableListOf<String>()
        content { ConversationPanel(s, (compose.activity.application as PocketApplication).repository, null, {}, {}, onCollab = { asked += it }) }
        compose.onNodeWithTag("conversation-menu-handoff").performScrollTo().assertIsEnabled().performClick()
        compose.onNodeWithTag("conversation-menu-delegate").performScrollTo().assertIsEnabled().performClick()
        assertEquals(listOf("handoff", "delegate"), asked)
        // Another agent's conversation can be handed on as well, and its background program stopped from here.
        compose.runOnIdle { s = state(theirs) }
        compose.waitForIdle()
        assertTrue(exists("conversation-menu-handoff")); assertTrue(exists("conversation-agent-stop"))
        // Not reached, they wait and say why.
        compose.runOnIdle { s = state(ours).copy(online = false) }
        compose.waitForIdle()
        compose.onNodeWithTag("conversation-menu-handoff").performScrollTo().assertIsNotEnabled()
        // An older computer links nothing and stops nothing: neither is on the page.
        compose.runOnIdle { s = state(theirs, setOf(AgentsCapability)) }
        compose.waitForIdle()
        assertFalse(exists("conversation-menu-handoff")); assertFalse(exists("conversation-menu-delegate")); assertFalse(exists("conversation-agent-stop"))
    }
}
