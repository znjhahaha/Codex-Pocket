package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.PocketApplication
import dev.codexpocket.app.data.*
import dev.codexpocket.app.ui.kit.PocketLightColors
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * A conversation with another agent beside one of Codex's: it says whose it is, its agent's mode stands where Codex's
 * permissions do, and what only Codex answers is not on the page at all, while Codex's own page is as it was.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AgentConversationUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private lateinit var view: android.view.View
    private val codexRuntime = RuntimeInfo("codex-rt", "cli", "0.172.0", "store", true, setOf("c"), setOf("thread/read", "turn/start", "turn/steer", "turn/interrupt",
        "thread/queue/add", "thread/fork", "thread/compact/start", "thread/goal/set", "thread/name/set", "thread/resume", "thread/archive", "thread/edit/prepare",
        "thread/permissions/read", "thread/context/read", "references/list", "model/list", "thread/settings/update"),
        mapOf("thread/settings/update" to setOf("serviceTier")))
    private val claudeRuntime = RuntimeInfo("claude-rt", "cli", "unknown", "claude-store", true, setOf("a"), setOf("thread/start", "thread/read", "thread/resume",
        "thread/name/set", "thread/archive", "thread/unarchive", "turn/start", "turn/interrupt", "model/list", "thread/settings/update", "thread/settings/read",
        "thread/context/read", "workspace/list"), mapOf("thread/settings/update" to setOf("threadId", "agentMode")), role = "agentHost", agent = "claude", agentName = "Claude Code")
    private val ours = ChatEntity(ThreadKey("pc", "store", "c"), "codex-rt", "cli", "Codex 的对话", "", "D:/work", 0, "idle", false)
    private val theirs = ChatEntity(ThreadKey("pc", "claude-store", "a"), "claude-rt", "cli", "Claude 的对话", "", "D:/work", 0, "idle", false, agent = "claude")
    private val modes = AgentModes("default", listOf(AgentMode("default", "Default", "Asks before it acts"), AgentMode("plan", "Plan Mode", "Plans before it edits"),
        AgentMode("bypassPermissions", "Bypass Permissions", "Never asks")))
    private fun state(chat: ChatEntity, mode: String? = "default") = PocketState(initialized = true, paired = true, online = true, computerId = "pc", computerName = "工作电脑",
        runtimes = listOf(codexRuntime, claudeRuntime), capabilities = setOf(AgentsCapability), chats = listOf(ours, theirs), selected = chat,
        agents = listOf(AgentInfo("claude", "Claude Code", installed = true, online = true, runtimeId = "claude-rt", configStoreId = "claude-store")),
        agentModes = mapOf(theirs.key to modes.copy(current = mode)), conversationLoadState = ConversationLoadState.Ready, draft = DraftEntity(chat.key))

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
    private fun described(label: String) = compose.onAllNodesWithContentDescription(label, useUnmergedTree = true).fetchSemanticsNodes().size
    /** How many pixels inside [tag] are exactly [color]. */
    private fun painted(tag: String, color: Int): Int {
        val b = compose.onNodeWithTag(tag, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        return compose.runOnIdle {
            val bitmap = android.graphics.Bitmap.createBitmap(view.width, view.height, android.graphics.Bitmap.Config.ARGB_8888)
            view.draw(android.graphics.Canvas(bitmap))
            val width = b.right.toInt() - b.left.toInt(); val height = b.bottom.toInt() - b.top.toInt()
            IntArray(width * height).also { bitmap.getPixels(it, 0, width, b.left.toInt(), b.top.toInt(), width, height); bitmap.recycle() }.count { it == color }
        }
    }
    @Composable private fun Composer(s: PocketState, running: Boolean = false, onMode: () -> Unit = {}) {
        PocketComposer("", s.modelSelectionLabel, "", running, ComposerAvailability(send = false, steer = false, attach = true, stop = running), {}, {}, {}, {}, {}, {}, {},
            referencesEnabled = s.supports("references/list"), onPermissions = onMode, permissionLabel = s.permissions.label, offers = composerOffers(s),
            agentMode = composerAgentMode(s), placeholder = s.agentMark(s.selected)?.let { "给 $it 发消息…" })
    }

    @Test fun aRowOfTheHomeListCarriesItsAgentsNameWhereCodexsCarriesTheTerminalMark() {
        content { ChatsHome(PocketPreviewStates.home.copy(computerId = "pc", chats = listOf(ours, theirs), runtimes = listOf(codexRuntime, claudeRuntime),
            agents = state(theirs).agents), {}, {}, { _, _, _ -> }, {}, {}) }
        // Its agent's own mark, said aloud by the agent's name, and drawn in the agent's colour.
        compose.onNodeWithTag("home-agent-${theirs.key.encoded}", useUnmergedTree = true).assertIsDisplayed().assertContentDescriptionEquals("Claude Code")
        assertTrue(painted("home-agent-${theirs.key.encoded}", AgentLooks.Claude.toArgb()) > 20)
        assertFalse("an agent's conversation is not Codex CLI's", exists("home-cli-${theirs.key.encoded}"))
        assertTrue(exists("home-cli-${ours.key.encoded}")); assertFalse(exists("home-agent-${ours.key.encoded}"))
        assertEquals(1, described("CLI 会话"))
        assertFalse(said("CLI"))
    }

    @Test fun theComposerSaysTheAgentsModeWhereCodexsHasItsPermissions() {
        var s by mutableStateOf(state(theirs))
        var opened = 0
        content { Composer(s, onMode = { opened++ }) }
        val pill = compose.onNodeWithTag("composer-agent-mode")
        pill.assertIsDisplayed().assertTextEquals("Default").assertContentDescriptionEquals("模式：Default").assertHasClickAction()
        assertEquals("已收起", pill.fetchSemanticsNode().config[SemanticsProperties.StateDescription])
        assertEquals("nothing of Codex's permissions", 0, described("会话权限"))
        assertFalse("no line under the composer while the agent asks before it acts", exists("composer-footnote"))
        assertTrue(said("给 Claude Code 发消息…")); assertFalse(said("给 Codex 发消息…"))
        assertEquals(0, painted("composer-agent-mode", PocketLightColors.warningSoft.toArgb()))
        pill.performClick()
        assertEquals(1, opened)
        // The agent changes its own mode: the composer says the new one.
        compose.runOnIdle { s = state(theirs, "plan") }
        pill.assertTextEquals("Plan Mode")
        // A change on its way is shown as one, and a mode none is in force of is "模式".
        compose.runOnIdle { s = state(theirs, "plan").copy(agentModePending = setOf(theirs.key)) }
        assertEquals("正在切换模式", pill.fetchSemanticsNode().config[SemanticsProperties.StateDescription])
        compose.runOnIdle { s = state(theirs, null) }
        pill.assertTextEquals("模式")
        // An agent that offers no modes has no pill, and still nothing of Codex's in its place.
        compose.runOnIdle { s = state(theirs).copy(agentModes = emptyMap()) }
        compose.waitForIdle()
        assertFalse(exists("composer-agent-mode")); assertEquals(0, described("会话权限")); assertFalse(exists("composer-footnote"))
    }

    @Test fun aModeThatNeverAsksIsShownInTheCautionColourAndSaidUnderTheComposer() {
        content { Composer(state(theirs, "bypassPermissions")) }
        val pill = compose.onNodeWithTag("composer-agent-mode")
        pill.assertTextEquals("Bypass Permissions")
        assertEquals("不会请你确认", pill.fetchSemanticsNode().config[SemanticsProperties.StateDescription])
        compose.onNode(hasText("此模式下 Claude Code 不会请你确认") and hasAnyAncestor(hasTestTag("composer-footnote")), useUnmergedTree = true).assertIsDisplayed()
        val box = compose.onNodeWithTag("composer-agent-mode").fetchSemanticsNode().boundsInRoot
        val fill = painted("composer-agent-mode", PocketLightColors.warningSoft.toArgb())
        assertTrue("the capsule is filled with the caution colour: $fill of ${(box.width * box.height).toInt()} pixels", fill > box.width * box.height / 4)
        assertTrue("and written in it", painted("composer-agent-mode", PocketLightColors.warning.toArgb()) > 0)
        pill.assertHasClickAction().assertIsEnabled()
    }

    @Test fun codexsOwnComposerIsAsItWas() {
        content { Composer(state(ours)) }
        assertFalse(exists("composer-agent-mode"))
        assertEquals(1, described("会话权限"))
        compose.onNode(hasText(PermissionState().label) and hasAnyAncestor(hasTestTag("composer-footnote")), useUnmergedTree = true).assertIsDisplayed()
        assertTrue(said("给 Codex 发消息…"))
        assertEquals(ComposerOffers(), composerOffers(state(ours)))
        assertNull(composerAgentMode(state(ours)))
        assertEquals(ComposerOffers(permissions = false, steer = false, queue = false, references = false), composerOffers(state(theirs)))
        assertEquals(ComposerAgentMode("Default"), composerAgentMode(state(theirs)))
        assertEquals(ComposerAgentMode("Bypass Permissions", warning = "此模式下 Claude Code 不会请你确认", icon = PocketIcons.Lightning),
            composerAgentMode(state(theirs, "bypassPermissions")))
        assertEquals("a mode is drawn by what kind of mode it is", PocketIcons.Checklist, composerAgentMode(state(theirs, "plan"))?.icon)
    }

    @Test fun aTurnOfAnAgentThatTakesNeitherSteeringNorAQueueCanOnlyBeStopped() {
        var s by mutableStateOf(state(theirs))
        content { Composer(s, running = true) }
        assertFalse(exists("composer-steer")); assertFalse(exists("composer-send"))
        assertEquals(1, described("停止本轮任务"))
        compose.onNodeWithTag("composer-agent-mode").assertIsDisplayed().assertTextEquals("Default")
        // Codex's running turn keeps its steering, its stop and its queue.
        compose.runOnIdle { s = state(ours) }
        compose.waitForIdle()
        assertTrue(exists("composer-steer")); assertTrue(exists("composer-send"))
        assertEquals(1, described("停止本轮任务"))
    }

    @Test fun theMenuListsWhatTheAgentOffersMarksTheOneInForceAndRefusesNone() {
        var offered by mutableStateOf(modes.copy(current = "plan"))
        var enabled by mutableStateOf(true)
        var note by mutableStateOf<String?>(null)
        val asked = mutableListOf<String>()
        content { AgentModePanel("Claude Code", offered, enabled, note, {}, { asked += it }, agentId = "claude") }
        compose.onNodeWithTag("agent-mode-panel").assertIsDisplayed()
        assertTrue(said("Claude Code 的模式"))
        // Whose modes they are, by its mark in its own colour.
        assertTrue(painted("agent-mode-mark", AgentLooks.Claude.toArgb()) > 20)
        compose.onNodeWithTag("agent-mode:plan").assertIsSelected().assertTextContains("Plan Mode").assertTextContains("Plans before it edits")
        compose.onNodeWithTag("agent-mode:default").assertIsNotSelected().assertTextContains("Default").assertTextContains("Asks before it acts")
        assertEquals(1, described("当前模式"))
        assertFalse(exists("agent-mode-caution"))
        compose.onNodeWithTag("agent-mode:plan").performClick()
        assertTrue("the one in force is not asked for again", asked.isEmpty())
        compose.onNodeWithTag("agent-mode:default").performClick()
        // A mode that never asks is open to choosing like the others; in force, it is said to be one.
        compose.onNodeWithTag("agent-mode:bypassPermissions").assertIsEnabled().performClick()
        assertEquals(listOf("default", "bypassPermissions"), asked)
        compose.runOnIdle { offered = modes.copy(current = "bypassPermissions") }
        compose.onNodeWithTag("agent-mode-caution").assertTextEquals("此模式下 Claude Code 不会请你确认")
        compose.onNodeWithTag("agent-mode:bypassPermissions").assertIsSelected()
        // Where nothing can be chosen just now, why is said.
        compose.runOnIdle { enabled = false; note = "正在切换模式" }
        compose.onNodeWithTag("agent-mode-note").assertTextEquals("正在切换模式")
        compose.onNodeWithTag("agent-mode:default").assertIsNotEnabled()
        compose.onNodeWithTag("agent-mode:default").performTouchInput { click() }
        assertEquals(2, asked.size)
    }

    @Test fun theConversationMenuNamesTheAgentAndHoldsNothingThatIsCodexsAlone() {
        var s by mutableStateOf(state(theirs))
        content { ConversationPanel(s, (compose.activity.application as PocketApplication).repository, null, {}, {}) }
        compose.onNodeWithTag("conversation-agent-line").assertIsDisplayed()
        assertTrue(said("Claude Code")); assertTrue(said("在「工作电脑」上运行"))
        compose.onNodeWithText("重命名").assertIsDisplayed().assertIsEnabled()
        compose.onNodeWithText("置顶").assertIsDisplayed()
        compose.onNodeWithText("归档会话").assertExists()
        compose.onNodeWithText("项目文件").assertExists()
        for (codexs in listOf("会话接手", "复制会话链接", "分支聊天", "旁支讨论", "目标", "在电脑上继续", "账户额度", "选择额度来源"))
            assertFalse("$codexs is Codex's and is not offered, able or not", said(codexs))
        // Its runtime gone, the line says so and what was offered waits for the agent by name.
        compose.runOnIdle { s = state(theirs).copy(runtimes = listOf(codexRuntime)) }
        assertTrue(said("「工作电脑」上没有在运行"))
        assertEquals("等待 Claude Code 就绪", actionUnavailableReason(s, "thread/name/set"))
        // Codex's own conversation keeps every one of them.
        compose.runOnIdle { s = state(ours) }
        compose.waitForIdle()
        assertFalse(exists("conversation-agent-line"))
        for (codexs in listOf("会话接手", "复制会话链接", "重命名", "分支聊天", "旁支讨论", "目标", "在电脑上继续", "账户额度")) assertTrue(codexs, said(codexs))
        assertEquals("等待 Codex 就绪", actionUnavailableReason(state(ours).copy(runtimes = emptyList()), "thread/name/set"))
    }

    @Test fun theListOfActionsLeavesOutWhatAnAgentDoesNotAnswer() {
        var s by mutableStateOf(state(theirs))
        content { ConversationActionsList(s, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}) }
        compose.onNodeWithText("重命名").assertIsDisplayed()
        for (codexs in listOf("分支聊天", "旁支讨论", "目标", "压缩上下文", "在电脑上继续", "快速模式")) assertFalse(codexs, said(codexs))
        assertFalse("nothing of Codex's is listed as unavailable either", compose.onAllNodes(hasText("暂不可用", substring = true)).fetchSemanticsNodes().isNotEmpty())
        compose.runOnIdle { s = state(ours) }
        compose.waitForIdle()
        for (codexs in listOf("重命名", "分支聊天", "旁支讨论", "目标", "压缩上下文", "在电脑上继续")) assertTrue(codexs, said(codexs))
    }

    @Test fun theHeaderSaysWhoseConversationItIsAheadOfWhereItRuns() {
        var s by mutableStateOf(state(theirs))
        content { ConversationHeader(s, {}, {}, {}) }
        compose.onNodeWithTag("conversation-agent", useUnmergedTree = true).assertIsDisplayed().assertTextEquals("Claude Code · 工作电脑")
        compose.onNodeWithTag("conversation-title", useUnmergedTree = true).assertTextEquals("Claude 的对话")
        // Its mark stands where Codex's page has the dot, lit in its own colour while the computer is reached.
        assertTrue(painted("conversation-agent-mark", AgentLooks.Claude.toArgb()) > 10)
        compose.runOnIdle { s = state(theirs).copy(online = false) }
        compose.waitForIdle()
        assertEquals("and gone quiet when it is not", 0, painted("conversation-agent-mark", AgentLooks.Claude.toArgb()))
        compose.runOnIdle { s = state(ours) }
        compose.waitForIdle()
        assertFalse(exists("conversation-agent")); assertFalse(exists("conversation-agent-mark")); assertTrue(said("工作电脑")); assertFalse(said("Claude Code · 工作电脑"))
    }

    @Test fun compactingIsNotOfferedBesideAnAgentsContextAndStaysBesideCodexs() {
        var s by mutableStateOf(state(theirs))
        content { ContextIndicator(s, {}) }
        compose.onNodeWithTag("context-indicator").performClick()
        compose.onNodeWithTag("context-details-toggle").assertExists()
        assertFalse(exists("context-compact"))
        compose.runOnIdle { s = state(ours) }
        compose.waitForIdle()
        if (!exists("context-details-toggle")) compose.onNodeWithTag("context-indicator").performClick()
        compose.onNodeWithTag("context-compact").assertExists()
    }

    @Test fun anAgentsOwnModelsAreListedWithNoLightningAndNoPlanSwitch() {
        val sonnet = NativeModel("sonnet", "sonnet", "Sonnet", "", listOf("low", "high"), "high", true, true)
        val opus = NativeModel("opus", "opus", "Opus", "", listOf("low", "high"), "high", true, false)
        var s by mutableStateOf(state(theirs).copy(models = listOf(sonnet, opus), modelCatalogState = ModelCatalogState.Ready))
        // As the root wires it: the lightning only where Fast is Codex's to give.
        content { ModelSheet(s, { _, _ -> }, {}, onFast = if (s.selected!!.isCodex || s.activeRuntime?.supportsServiceTier == true) ({}) else null) }
        compose.onNodeWithTag("model-row-sonnet").assertExists(); compose.onNodeWithTag("model-row-opus").assertExists()
        assertFalse(exists("composer-fast")); assertFalse(exists("composer-plan"))
        assertEquals("Sonnet", s.modelSelectionLabel)
        compose.runOnIdle { s = state(ours).copy(models = listOf(sonnet.copy(serviceTiers = setOf("fast"))), modelCatalogState = ModelCatalogState.Ready) }
        compose.waitForIdle()
        assertTrue(exists("composer-fast"))
    }

    private fun item(id: String, type: String, body: JsonObjectBuilder.() -> Unit) = TimelineItem.from("turn", buildJsonObject { put("id", id); put("type", type); body() }, true)
    private val exchange = listOf(
        item("user", "userMessage") { put("content", buildJsonArray { add(buildJsonObject { put("type", "text"); put("text", "把登录页改一下") }) }) },
        item("answer", "agentMessage") { put("text", "改好了。") })
    private val talk = NativeTimeline(exchange.associateByTo(linkedMapOf()) { it.key }, completedTurns = setOf("turn"),
        turns = mapOf("turn" to NativeTurnInfo("turn", status = "completed")))

    /** The whole conversation page over the app's own repository, which is paired with nothing: what is shown comes from the state given. */
    private fun page(s: PocketState) {
        val repo = (compose.activity.application as PocketApplication).repository
        compose.activity.runOnUiThread { compose.activity.setContent { PocketTheme("light") {
            CompositionLocalProvider(LocalPocketGlass provides false, LocalPocketGlassPreferences provides PocketGlassPreferences(false, false, false),
                LocalConversationAgent provides s.agentMark(s.selected)) {
                PocketBackdrop { ProvideMarkdownRendering { key(s.selected?.key) {
                    ChatScreen(s.copy(timeline = talk, conversationCached = true), repo, {}, {}, {}, header = { ConversationHeader(s, {}, {}, {}) })
                } } }
            }
        } } }
        compose.waitForIdle()
        // Rows are projected off the main thread and shown once their layout has come to rest.
        compose.waitUntil(10_000) { compose.onAllNodesWithTag("transcript-row:user", useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() ||
            compose.onAllNodes(hasText("把登录页改一下", substring = true), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }
        repeat(80) { compose.mainClock.advanceTimeBy(16); compose.waitForIdle() }
    }

    @Test fun onThePageOfAnAgentsConversationNothingOfCodexsIsLeftAndCodexsPageKeepsItAll() {
        page(state(theirs))
        compose.onNodeWithTag("composer-agent-mode").assertIsDisplayed().assertTextEquals("Default")
        compose.onNodeWithTag("conversation-agent", useUnmergedTree = true).assertTextEquals("Claude Code · 工作电脑")
        assertEquals(0, described("会话权限"))
        assertEquals("a turn of another agent's cannot be withdrawn and rewritten", 0, described("编辑此消息"))
        assertFalse(exists("conversation-recovery")); assertFalse(exists("thread-ownership")); assertFalse(exists("native-queue"))
        assertFalse(exists("conversation-read-failed"))
        assertTrue(said("给 Claude Code 发消息…"))
        // The mode opens its menu from the composer; choosing is the repository's to send (AgentRepositoryTest).
        compose.onNodeWithTag("composer-agent-mode").performClick()
        compose.onNodeWithTag("agent-mode-panel").assertIsDisplayed()
        compose.onNodeWithTag("agent-mode:default").assertIsSelected()
        compose.onNodeWithTag("agent-mode:plan").assertIsEnabled().performClick()
        compose.waitForIdle()
        assertFalse("chosen, the menu is put away", exists("agent-mode-panel"))

        page(state(ours))
        assertFalse(exists("composer-agent-mode")); assertFalse(exists("conversation-agent"))
        assertEquals(1, described("会话权限"))
        assertEquals(1, described("编辑此消息"))
        assertTrue(said("给 Codex 发消息…"))
    }

    @Test fun anAgentThatCouldNotBeStartedIsSaidOnThePageWithTheWayToReadAgain() {
        val why = "电脑已连上，但 Claude Code 没有启动起来。请在电脑上确认 Claude Code 可用后再试"
        page(state(theirs).copy(runtimes = listOf(codexRuntime), conversationLoadState = ConversationLoadState.Failed, conversationLoadError = why))
        compose.onNodeWithTag("conversation-read-failed").assertIsDisplayed()
        compose.onNode(hasText(why) and hasAnyAncestor(hasTestTag("conversation-read-failed")), useUnmergedTree = true).assertIsDisplayed()
        compose.onNode(hasText("重新读取") and hasAnyAncestor(hasTestTag("conversation-read-failed"))).assertHasClickAction()
        // Nothing of Codex's recovery is offered for it: no take-over, no ownership.
        assertFalse(exists("conversation-recovery")); assertFalse(exists("recovery-action")); assertFalse(said("重新核验"))
        assertEquals("会话读取失败", state(theirs).copy(runtimes = listOf(codexRuntime), conversationLoadState = ConversationLoadState.Failed).automaticConnectionLabel())
    }
}
