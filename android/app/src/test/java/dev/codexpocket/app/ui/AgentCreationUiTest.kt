package dev.codexpocket.app.ui

import androidx.activity.compose.setContent
import androidx.compose.runtime.*
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import dev.codexpocket.app.MainActivity
import dev.codexpocket.app.data.*
import dev.codexpocket.wire.ExecutionTarget
import dev.codexpocket.wire.ExecutionTargetKind
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The new conversation page where the computer hosts other agents: who is offered, what choosing one changes, what is sent. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "zh-rCN-w412dp-h915dp-xxhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class AgentCreationUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val claude = AgentInfo("claude", "Claude Code", installed = true, online = true, runtimeId = "claude-rt", configStoreId = "claude-store")
    private val gemini = AgentInfo("gemini", "Gemini CLI", installed = true, online = false)
    private val failed = AgentInfo("opencode", "OpenCode", installed = true, online = false, reason = "start_failed", detail = "host")
    private val absent = AgentInfo("qwen", "Qwen Code", installed = false, online = false, reason = "not_installed")
    private val outdated = AgentInfo("goose", "Goose", installed = true, online = false, reason = "adapter_missing")
    private fun runtime(source: String) = RuntimeInfo(source, source, "0.170.0", "store", true, emptySet(), setOf("thread/start"))
    private var state by mutableStateOf(PocketState(online = true, computerId = "pc", computerName = "工作电脑",
        runtimes = listOf(runtime("desktop"), runtime("cli")), capabilities = setOf("thread/start", AgentsCapability),
        agents = listOf(claude, gemini, failed, absent, outdated)))
    private var location by mutableStateOf<ExecutionTarget?>(null)
    private val codexs = mutableListOf<List<Any?>>()
    private val agents = mutableListOf<Pair<String, String>>()
    private var refreshes = 0
    private val imports = mutableListOf<String>()
    private var shown = 0
    private val preferences get() = compose.activity.getSharedPreferences("settings", 0)

    private fun show(fresh: Boolean = true) {
        if (fresh) preferences.edit().clear().commit()
        val showing = ++shown
        compose.activity.runOnUiThread {
            // A page opened anew: nothing of an earlier showing is carried over but what the preferences keep.
            compose.activity.setContent { key(showing) { PocketTheme("light") { PocketBackdrop {
                CompositionLocalProvider(LocalExecutionLocation provides location) {
                    NewChatDialog(state, {}, onCreateWithAgent = { agent, cwd -> agents.add(agent to cwd) }, onRefreshAgents = { refreshes++ },
                        onImport = { imports.add(it) }) {
                        mode, path, runtime, create -> codexs.add(listOf(mode, path, runtime, create))
                    }
                }
            } } } }
        }
        compose.waitForIdle()
    }
    private fun choose(agent: String) = compose.onNodeWithTag("creation-agent:$agent").performScrollTo().performClick()
    private fun chosen(agent: String) = compose.onNodeWithTag("creation-agent:$agent").assertIsSelected()
    private fun path(value: String) = compose.onNodeWithTag("project-path").performScrollTo().performTextReplacement(value)
    private fun submit() = compose.onNodeWithTag("project-submit").performClick()
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()

    @Test fun whoDoesTheWorkIsAskedOnlyOfAComputerWhoseHelperHostsAgents() {
        state = state.copy(capabilities = setOf("thread/start"))
        show()
        assertFalse("an older helper is told of none", exists("creation-agents"))
        assertEquals(0, refreshes)
        submit()
        assertEquals(1, codexs.size); assertTrue(agents.isEmpty())
        compose.runOnIdle { state = state.copy(capabilities = setOf("thread/start", AgentsCapability)) }
        compose.onNodeWithTag("creation-agents").assertExists()
        compose.onNodeWithText("由谁来做").assertExists()
        chosen(CodexAgent)
        assertTrue("opening the page reads the list again", refreshes > 0)
        // This phone and an SSH host run Codex only.
        for (kind in listOf(ExecutionTargetKind.ThisPhone, ExecutionTargetKind.LinuxSsh)) {
            compose.runOnIdle { location = ExecutionTarget("elsewhere", kind, "elsewhere", "pc") }
            compose.waitForIdle()
            assertFalse(kind.name, exists("creation-agents"))
        }
        compose.runOnIdle { location = ExecutionTarget("computer", ExecutionTargetKind.Computer, "工作电脑", "pc") }
        compose.onNodeWithTag("creation-agents").assertExists()
    }

    @Test fun codexAndEveryAgentTheComputerHasAreChoicesAndARunningOneSaysSo() {
        show()
        chosen(CodexAgent)
        compose.onNodeWithTag("creation-agent:claude").assertIsNotSelected().assertTextContains("Claude Code").assertTextContains("运行中")
        compose.onNodeWithTag("creation-agent:gemini").assertIsNotSelected().assertTextEquals("Gemini CLI")
        compose.onNodeWithTag("creation-agent:opencode").assertTextContains("OpenCode").assertTextContains("上次没有启动起来")
        assertFalse(exists("creation-agent:qwen")); assertFalse(exists("creation-agent:goose"))
        choose("gemini")
        chosen("gemini"); compose.onNodeWithTag("creation-agent:$CodexAgent").assertIsNotSelected()
        choose(CodexAgent)
        chosen(CodexAgent); compose.onNodeWithTag("creation-agent:gemini").assertIsNotSelected()
        assertTrue("choosing is not creating", codexs.isEmpty() && agents.isEmpty())
    }

    @Test fun whatTheComputerCannotRunIsNamedUnderAFoldWithWhyAndIsNotAChoice() {
        show()
        compose.onNodeWithTag("creation-agents-more").performScrollTo().assertTextContains("更多 Agent")
        assertFalse("folded until asked for", exists("creation-agent-other:qwen"))
        compose.onNodeWithTag("creation-agents-more").performClick()
        compose.onNodeWithTag("creation-agent-other:qwen").performScrollTo().assertIsDisplayed()
        compose.onNode(hasText("Qwen Code") and hasAnyAncestor(hasTestTag("creation-agents-others"))).assertExists()
        compose.onNode(hasText("电脑上未安装") and hasAnyAncestor(hasTestTag("creation-agents-others"))).assertExists()
        compose.onNode(hasText("Goose") and hasAnyAncestor(hasTestTag("creation-agents-others"))).assertExists()
        compose.onNode(hasText("电脑端 Pocket 需要更新") and hasAnyAncestor(hasTestTag("creation-agents-others"))).assertExists()
        compose.onAllNodes(hasAnyAncestor(hasTestTag("creation-agents-others")) and hasClickAction()).assertCountEquals(0)
        compose.onNodeWithTag("creation-agents-more").assertTextContains("收起").performClick()
        compose.waitForIdle()
        assertFalse(exists("creation-agent-other:qwen"))
        // With nothing the computer cannot run there is no fold.
        compose.runOnIdle { state = state.copy(agents = listOf(claude, gemini)) }
        compose.waitForIdle()
        assertFalse(exists("creation-agents-more"))
        assertEquals(CreationAgents(listOf(claude, gemini, failed), listOf(absent, outdated)), creationAgents(listOf(claude, gemini, failed, absent, outdated)))
        assertEquals(listOf("运行中", null, "上次没有启动起来", "电脑上未安装", "电脑端 Pocket 需要更新"),
            listOf(claude, gemini, failed, absent, outdated).map(::creationAgentNote))
        // Its Host runs and nobody is signed in to it: that is what is said, and it can still be chosen once someone is.
        val signedOut = claude.copy(reason = AgentUnavailableException.AuthRequired)
        assertEquals("电脑上未登录", creationAgentNote(signedOut))
        assertEquals(listOf(signedOut), creationAgents(listOf(signedOut)).offered)
    }

    @Test fun choosingAnAgentFoldsAwayWhatIsCodexsAloneAndSubmitsThroughTheAgent() {
        show()
        compose.onNodeWithText("新建目录").assertExists()
        compose.onNodeWithTag("project-advanced").assertExists()
        compose.onNodeWithTag("project-submit").assertIsEnabled()
        choose("claude")
        chosen("claude")
        compose.waitForIdle()
        // Desktop or CLI, which runtime, a new directory, the default directory: all Codex's, none of it left on the page.
        assertFalse(exists("project-advanced")); assertFalse(exists("session-mode:cli"))
        compose.onNodeWithText("新建目录").assertDoesNotExist(); compose.onNodeWithText("已有目录").assertDoesNotExist()
        compose.onNodeWithText("创建时连接 Codex CLI").assertDoesNotExist()
        compose.onNodeWithTag("project-picker-open").assertTextContains("选择目录")
        // It starts in a directory the computer has: until one is named the button waits, and says why.
        compose.onNodeWithTag("project-submit").assertIsNotEnabled()
        compose.onNodeWithTag("project-agent-directory").assertTextEquals("Claude Code 需要一个电脑上已有的目录")
        path("D:/work/app")
        assertFalse(exists("project-agent-directory"))
        compose.onNodeWithTag("project-submit").assertIsEnabled().assertTextContains("开始对话")
        submit()
        assertEquals(listOf("claude" to "D:/work/app"), agents)
        assertTrue("nothing is asked of Codex", codexs.isEmpty())
        // Back with Codex the page is as it was, and the directory may be left to the default again.
        choose(CodexAgent)
        compose.onNodeWithText("新建目录").assertExists()
        compose.onNodeWithTag("project-advanced").performScrollTo().assertIsDisplayed()
        path("")
        compose.onNodeWithTag("project-submit").assertIsEnabled()
        submit()
        assertEquals(1, agents.size)
        assertEquals(listOf(SessionMode.Desktop, "", "desktop", false), codexs.single())
    }

    @Test fun aNewDirectoryAskedForUnderCodexIsNotCarriedOverToAnAgent() {
        show()
        compose.onNodeWithText("新建目录").performClick()
        compose.onNodeWithTag("project-path").performTextInput("D:/work/brand-new")
        choose("gemini")
        compose.waitForIdle()
        compose.onNodeWithTag("project-submit").assertIsNotEnabled().assertTextContains("开始对话")
        path("D:/work/existing")
        submit()
        assertEquals(listOf("gemini" to "D:/work/existing"), agents)
        assertTrue(codexs.isEmpty())
    }

    @Test fun theChoiceIsRememberedForTheComputerAndIsCodexAgainOnceThatAgentIsGone() {
        show()
        choose("claude"); path("D:/work/app"); submit()
        assertEquals("claude", preferences.getString("creation.agent.pc", null))
        show(fresh = false)
        chosen("claude")
        compose.onNodeWithTag("project-picker-open").assertTextContains("D:/work/app")
        submit()
        assertEquals(listOf("claude" to "D:/work/app", "claude" to "D:/work/app"), agents)
        // The computer no longer has it: Codex takes the conversation, with everything of Codex's back on the page.
        compose.runOnIdle { state = state.copy(agents = listOf(gemini, claude.copy(installed = false, online = false, reason = "not_installed"))) }
        compose.waitForIdle()
        chosen(CodexAgent)
        compose.onNodeWithTag("project-advanced").assertExists()
        submit()
        assertEquals(1, codexs.size); assertEquals(2, agents.size)
        assertEquals("what was sent is what is remembered", CodexAgent, preferences.getString("creation.agent.pc", null))
        // Another computer keeps its own.
        preferences.edit().putString("creation.agent.pc", "gemini").commit()
        state = state.copy(computerId = "other-pc")
        show(fresh = false)
        chosen(CodexAgent)
        state = state.copy(computerId = "pc")
        show(fresh = false)
        chosen("gemini")
    }

    @Test fun whileTheAgentIsBeingReachedTheChoicesAreHeldAndTheReasonForAFailureIsShown() {
        show()
        choose("claude"); path("D:/work/app"); submit()
        compose.runOnIdle { state = state.copy(actionStatus = mapOf("create" to ActionStatus(loading = true, phase = "正在连接 Claude Code"))) }
        compose.onNodeWithText("正在连接 Claude Code").assertIsDisplayed()
        compose.onNodeWithTag("project-submit").assertIsNotEnabled()
        compose.onNodeWithTag("creation-agent:$CodexAgent").assertIsNotEnabled()
        compose.onNodeWithTag("creation-agent:claude").assertIsSelected().assertIsNotEnabled()
        compose.runOnIdle { state = state.copy(actionStatus = mapOf("create" to ActionStatus(error = "这台电脑上没有安装 Claude Code"))) }
        compose.onNodeWithTag("project-create-error").assertTextEquals("这台电脑上没有安装 Claude Code")
        chosen("claude")
        compose.onNodeWithTag("project-picker-open").assertTextContains("D:/work/app")
        compose.onNodeWithTag("project-submit").assertIsEnabled()
        assertEquals(1, agents.size)
    }

    @Test fun inEnglishTheAppsWordsAreTranslatedAndAnAgentsNameIsLeftAsGiven() {
        dev.codexpocket.app.PocketLanguage.choose("en")
        try {
            show()
            compose.onNodeWithText("Who does the work").assertExists()
            compose.onNodeWithTag("creation-agent:claude").assertTextContains("Claude Code").assertTextContains("Running")
            compose.onNodeWithTag("creation-agents-more").performScrollTo().assertTextContains("More agents").performClick()
            compose.onNode(hasText("Not installed on the computer") and hasAnyAncestor(hasTestTag("creation-agents-others"))).assertExists()
            choose("claude")
            compose.onNodeWithTag("project-agent-directory").assertTextEquals("Claude Code needs a folder that exists on the computer")
        } finally { dev.codexpocket.app.PocketLanguage.choose("system") }
    }

    @Test fun whatAnAgentWasAskedWithoutPocketCanBeBroughtInFromWhereItIsChosenWhereTheComputerCan() {
        show()
        assertFalse("Codex's conversations are all here already", exists("creation-import"))
        choose("claude")
        compose.waitForIdle()
        assertFalse("a helper that cannot bring them in offers nothing", exists("creation-import"))
        compose.runOnIdle { state = state.copy(capabilities = state.capabilities + HistoryImportCapability) }
        compose.waitForIdle()
        compose.onNodeWithTag("creation-import").performScrollTo().assertTextContains("导入 Claude Code 的历史会话", substring = true).performClick()
        assertEquals(listOf("claude"), imports)
        assertTrue("nothing is begun by it", agents.isEmpty() && codexs.isEmpty())
        choose(CodexAgent)
        compose.waitForIdle()
        assertFalse(exists("creation-import"))
    }
}
