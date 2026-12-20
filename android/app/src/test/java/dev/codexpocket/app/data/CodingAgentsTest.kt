package dev.codexpocket.app.data

import dev.codexpocket.wire.WireException
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.*
import org.junit.Test

/** Other coding agents as the phone holds them: who they are, where their conversations live, what may be asked of them. */
class CodingAgentsTest {
    private fun json(value: String): JsonObject = pocketJson.parseToJsonElement(value).jsonObject
    private fun runtime(id: String, agent: String = CodexAgent, store: String = "store", online: Boolean = true, name: String? = null,
        capabilities: Set<String>? = setOf("thread/start", "thread/read", "turn/start"), fields: Map<String, Set<String>> = emptyMap()) =
        RuntimeInfo(id, "cli", "unknown", store, online, emptySet(), capabilities, fields, agent = agent, agentName = name)
    private fun chat(id: String, runtime: String, agent: String = CodexAgent, store: String = "store") =
        ChatEntity(ThreadKey("pc", store, id), runtime, "cli", id, "", "D:/work", 0, "idle", false, agent = agent)
    private val claude = runtime("claude-rt", "claude", "claude-store", name = "Claude Code",
        fields = mapOf("thread/settings/update" to setOf("threadId", "agentMode")),
        capabilities = setOf("thread/start", "thread/read", "turn/start", "thread/settings/update", "model/list"))
    private val codex = runtime("codex-rt")
    private val theirs = chat("a", "claude-rt", "claude", "claude-store")
    private val ours = chat("c", "codex-rt")

    @Test fun anAgentIsReadAsTheComputerSaysItAndCodexIsNeverOne() {
        val read = AgentInfo.from(json("""{"id":"claude","name":"Claude Code","installed":true,"online":true,"runtimeId":"claude-rt","configStoreId":"claude-store","reason":null}"""))
        assertEquals(AgentInfo("claude", "Claude Code", installed = true, online = true, runtimeId = "claude-rt", configStoreId = "claude-store"), read)
        val failed = AgentInfo.from(json("""{"id":"gemini","installed":true,"online":false,"runtimeId":null,"configStoreId":"","reason":"start_failed","detail":"host"}"""))!!
        assertEquals("Gemini CLI", failed.name)
        assertNull(failed.runtimeId); assertNull(failed.configStoreId)
        assertEquals("start_failed", failed.reason); assertEquals("host", failed.detail)
        val absent = AgentInfo.from(json("""{"id":"mine","reason":"not_installed"}"""))!!
        assertEquals("mine", absent.name); assertFalse(absent.installed); assertFalse(absent.online)
        assertNull(AgentInfo.from(json("""{"id":"codex","installed":true}""")))
        assertNull(AgentInfo.from(json("""{"id":"  ","installed":true}""")))
        assertNull(AgentInfo.from(json("""{"installed":true}""")))
    }

    @Test fun anAgentIsCalledWhatTheComputerCallsItThenWhatPeopleDoThenItsId() {
        assertEquals("My Claude", agentDisplayName("claude", "  My Claude "))
        assertEquals("Claude Code", agentDisplayName("claude"))
        assertEquals("Claude Code", agentDisplayName("claude", "  "))
        assertEquals("some-agent", agentDisplayName("some-agent"))
        assertEquals("Codex", agentDisplayName(CodexAgent))
        assertEquals("Codex", agentDisplayName(""))
    }

    @Test fun aConversationIsMarkedWithItsAgentOnlyWhereItIsNotCodexs() {
        val listed = PocketState(agents = listOf(AgentInfo("claude", "Claude (work)", true, true)), runtimes = listOf(claude))
        assertNull(listed.agentMark(ours)); assertNull(listed.agentMark(null))
        assertEquals("the list's name comes first", "Claude (work)", listed.agentMark(theirs))
        assertEquals("then the runtime's", "Claude Code", PocketState(runtimes = listOf(claude.copy(agentName = "Claude Code"))).agentMark(theirs))
        assertEquals("then the known one", "Gemini CLI", PocketState().agentMark(chat("g", "x", "gemini")))
        assertTrue(ours.isCodex); assertFalse(theirs.isCodex); assertTrue(codex.isCodex); assertFalse(claude.isCodex)
    }

    @Test fun anAgentsConversationLivesInItsAgentsOwnRuntimeOfItsOwnStore() {
        val s = PocketState(online = true, runtimes = listOf(codex, claude, runtime("gemini-rt", "gemini", "claude-store")))
        assertEquals(claude, s.agentRuntime(theirs))
        assertNull("Codex's conversations have no such home", s.agentRuntime(ours))
        assertNull("another store", s.agentRuntime(theirs.copy(key = theirs.key.copy(configStoreId = "elsewhere"))))
        assertNull("not running", s.copy(runtimes = listOf(claude.copy(online = false))).agentRuntime(theirs))
        assertTrue(s.accessAllowsSending(theirs)); assertTrue(s.ownershipVerifiedFor(theirs))
        assertFalse("held by a runtime that is not its agent's", s.accessAllowsSending(theirs.copy(runtimeId = "codex-rt")))
        assertFalse(s.copy(online = false).ownershipVerifiedFor(theirs))
    }

    @Test fun anAgentsRuntimeSaysCliAndIsNotOneOfCodexs() {
        val s = PocketState(online = true, runtimes = listOf(codex, claude), capabilities = setOf("thread/start"))
        assertEquals(listOf(codex), sessionRuntimes(s.runtimes, SessionMode.Cli))
        assertEquals(listOf(codex), s.creationRuntimes(SessionMode.Cli))
        assertTrue(sessionRuntimes(listOf(claude), SessionMode.Cli).isEmpty())
    }

    @Test fun codexIsAskedAsAlwaysAndAnotherAgentOnlyForWhatItsRuntimeLists() {
        val s = PocketState(online = true, runtimes = listOf(codex.copy(capabilities = setOf("thread/read")), claude))
        assertTrue("also what an older helper never listed", s.serves("thread/fork", ours))
        assertTrue("and with its runtime gone", s.serves("thread/fork", ours.copy(runtimeId = "history:store")))
        assertTrue(s.serves("turn/start", theirs)); assertTrue(s.serves("thread/settings/update", theirs))
        for (method in listOf("thread/fork", "thread/compact/start", "thread/permissions/read", "thread/edit/prepare", "turn/steer", "thread/queue/add"))
            assertFalse(method, s.serves(method, theirs))
        assertFalse(s.serves("turn/start", null))
        assertFalse("its runtime is gone", s.copy(runtimes = listOf(codex)).serves("turn/start", theirs))
        assertFalse("a method switched off for that runtime", s.copy(disabledMethods = setOf("claude-rt:model/list")).serves("model/list", theirs))
        // What is shown at all: everything for Codex and where nothing is chosen, as it was; for another agent what is answered.
        assertTrue(s.offers("thread/fork", ours)); assertTrue(s.offers("thread/fork", null))
        assertFalse(s.offers("thread/fork", theirs)); assertTrue(s.offers("turn/start", theirs))
    }

    @Test fun theComputersRefusalOfAnAgentIsOneOfFourReasons() {
        fun from(code: String) = AgentUnavailableException.from("Claude Code", WireException(code, "refused"))
        assertEquals(AgentUnavailableException.NotInstalled, from("agent_not_installed")?.reason)
        assertEquals(AgentUnavailableException.AdapterMissing, from("agent_adapter_missing")?.reason)
        assertEquals(AgentUnavailableException.StartFailed, from("agent_start_failed")?.reason)
        assertEquals(AgentUnavailableException.AuthRequired, from("agent_auth_required")?.reason)
        assertEquals("Claude Code", from("agent_start_failed")?.agent)
        assertNull(from("unsupported")); assertNull(from("invalid_params")); assertNull(from("timeout"))
    }

    @Test fun aModeThatNeverAsksIsKnownByBypassOrYoloInItsIdOrName() {
        assertTrue(agentModeSkipsConfirmation("bypassPermissions"))
        assertTrue(agentModeSkipsConfirmation("BYPASS"))
        assertTrue(agentModeSkipsConfirmation("auto", "Bypass permissions"))
        assertTrue(agentModeSkipsConfirmation("yolo")); assertTrue(agentModeSkipsConfirmation("full", "YOLO mode"))
        for (id in listOf("default", "acceptEdits", "plan", "auto_edit", "ask")) assertFalse(id, agentModeSkipsConfirmation(id, id))
        assertFalse(agentModeSkipsConfirmation(null)); assertFalse(agentModeSkipsConfirmation(null, null))
        assertTrue(AgentMode("bypassPermissions", "Bypass Permissions").skipsConfirmation)
        assertFalse(AgentMode("plan", "Plan Mode", "Plans before it edits").skipsConfirmation)
    }

    @Test fun modesAreReadFromAThreadAndAnAgentThatOffersNoneHasNone() {
        val thread = json("""{"id":"a","agentModes":{"current":"plan","available":[
            {"id":"default","name":"Default","description":"Asks before acting"},
            {"id":"plan","name":"Plan Mode","description":" Plans first "},
            {"id":"bypassPermissions"}, {"id":"plan","name":"Again"}, {"name":"No id"}, 7]}}""")
        val modes = AgentModes.from(thread["agentModes"])!!
        assertEquals("plan", modes.current)
        assertEquals(listOf("default", "plan", "bypassPermissions"), modes.available.map { it.id })
        assertEquals(AgentMode("plan", "Plan Mode", "Plans first"), modes.currentMode)
        assertEquals("a mode that names itself by nothing else goes by its id", "bypassPermissions", modes.available.last().name)
        assertEquals("", modes.available.last().description)
        val none = AgentModes.from(json("""{"current":null,"available":[{"id":"default","name":"Default"}]}"""))!!
        assertNull(none.current); assertNull(none.currentMode)
        assertNull("one that is not offered is not in force", AgentModes.from(json("""{"current":"gone","available":[{"id":"default"}]}"""))!!.current)
        assertNull(AgentModes.from(json("""{"id":"a"}""")["agentModes"]))
        assertNull(AgentModes.from(json("""{"agentModes":null}""")["agentModes"]))
        assertNull(AgentModes.from(json("""{"current":"plan","available":[]}""")))
        assertNull(AgentModes.from(json("""{"current":"plan"}""")))
    }

    @Test fun modesAreKeptForAnAgentsConversationAndNeverForCodexs() {
        val modes = AgentModes("default", listOf(AgentMode("default", "Default"), AgentMode("plan", "Plan")))
        val kept = emptyMap<ThreadKey, AgentModes>().holding(theirs, modes)
        assertEquals(mapOf(theirs.key to modes), kept)
        assertTrue("an agent that stops offering any has none", kept.holding(theirs, null).isEmpty())
        assertTrue(emptyMap<ThreadKey, AgentModes>().holding(ours, modes).isEmpty())
        val s = PocketState(online = true, runtimes = listOf(codex, claude), selected = theirs, agentModes = kept + (ours.key to modes))
        assertEquals(modes, s.agentModesFor()); assertEquals(modes, s.agentModesFor(theirs))
        assertNull(s.agentModesFor(ours)); assertNull(s.agentModesFor(chat("other", "claude-rt", "claude", "claude-store")))
        assertNull(s.copy(selected = null).agentModesFor())
    }

    @Test fun anotherModeMayBeAskedForOnlyOfARunningRuntimeThatTakesItAndNotTwiceAtOnce() {
        val s = PocketState(online = true, runtimes = listOf(codex, claude), selected = theirs)
        assertTrue(claude.supportsAgentMode); assertFalse(codex.supportsAgentMode)
        assertTrue(s.canSetAgentMode()); assertTrue(s.canSetAgentMode(theirs))
        assertFalse(s.copy(online = false).canSetAgentMode())
        assertFalse("a change is on its way", s.copy(agentModePending = setOf(theirs.key)).canSetAgentMode())
        assertFalse("its runtime does not take a mode", s.copy(runtimes = listOf(claude.copy(capabilityFields = emptyMap()))).canSetAgentMode())
        assertFalse("nor answer the method", s.copy(runtimes = listOf(claude.copy(capabilities = setOf("turn/start")))).canSetAgentMode())
        assertFalse("its runtime is not running", s.copy(runtimes = listOf(claude.copy(online = false))).canSetAgentMode())
        assertFalse("held by another runtime", s.canSetAgentMode(theirs.copy(runtimeId = "old")))
        assertFalse(s.canSetAgentMode(theirs.copy(archived = true))); assertFalse(s.canSetAgentMode(ours)); assertFalse(s.copy(selected = null).canSetAgentMode())
        val unanswered = CommandEntity("c1", "pc", theirs.key, "turn/start", "unknown", 0, "")
        assertFalse("an earlier write of the conversation is unanswered", s.copy(commands = listOf(unanswered)).canSetAgentMode())
    }

    @Test fun anAgentThatNamesNoModelIsShownWithItsOwnDefault() {
        val listed = NativeModel("sonnet", "sonnet", "Sonnet", "", emptyList(), "", false, true)
        val other = NativeModel("opus", "opus", "Opus", "", emptyList(), "", false, false)
        val s = PocketState(runtimes = listOf(claude), selected = theirs, models = listOf(other, listed))
        assertEquals(listed, s.currentModel); assertEquals("Sonnet", s.modelSelectionLabel)
        assertEquals("the one chosen is the one shown", "Opus", s.copy(model = "opus").modelSelectionLabel)
        assertEquals("with no catalogue it is simply the agent", "Claude Code", s.copy(models = emptyList()).modelSelectionLabel)
        assertNull("Codex's conversation borrows nothing", s.copy(selected = ours).currentModel)
        assertEquals("模型未同步", s.copy(selected = ours).modelSelectionLabel)
    }
}
