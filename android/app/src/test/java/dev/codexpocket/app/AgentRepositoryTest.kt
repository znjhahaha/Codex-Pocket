package dev.codexpocket.app

import android.app.Application
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import dev.codexpocket.app.data.*
import dev.codexpocket.wire.*
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.*
import kotlinx.serialization.json.*
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The real Repository and Room against an in-memory broker that hosts Codex and one other agent. No agent is started
 * and no turn is ever sent: the fixture answers what the computer's helper and its adapter answer (docs/WIRE.md, Other agents).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
class AgentRepositoryTest {
    private lateinit var app: Application
    private lateinit var db: PocketDatabase
    private lateinit var repo: PocketRepository
    private val server = Fixture()
    private val codexKey = ThreadKey(Computer, "store", "codex-thread")
    private val agentKey = ThreadKey(Computer, "claude-store", "agent-thread")
    private val kept = ChatEntity(agentKey, "claude-rt", "cli", "Agent thread", "", "D:/work", 1, "idle", false, agent = "claude")

    /** [running]: whether the agent's Host is attached when the phone connects. [seed]: conversations the phone already holds. */
    private fun start(running: Boolean = true, seed: List<ChatEntity> = emptyList()) = runBlocking<Unit> {
        app = ApplicationProvider.getApplicationContext()
        app.getSharedPreferences("settings", 0).edit().clear().commit()
        db = Room.inMemoryDatabaseBuilder(app, PocketDatabase::class.java).build()
        seed.forEach { db.dao().putChat(it) }
        server.agentRunning = running
        val saved = PairedComputer(ConnectionConfig("wss://fixture.invalid", "room", "token", "00".repeat(32)), "phone", "secret", Computer, "Fixture")
        val storage = object : PairingStorage {
            override fun load() = saved
            override fun save(pair: PairedComputer) = Unit
            override fun forget() = Unit
        }
        repo = PocketRepository(app, { server.connection() }, storage, db, emptyFlow())
        await { it.initialized }
        repo.setForeground(true)
        await { it.online && it.chats.any { chat -> chat.key == codexKey } && it.agents.isNotEmpty() }
    }

    @After fun release() = runBlocking<Unit> {
        val field = PocketRepository::class.java.getDeclaredField("scope").apply { isAccessible = true }
        (field.get(repo) as CoroutineScope).coroutineContext[Job]!!.cancelAndJoin()
        db.close()
        assertTrue("Nothing here may spend a turn: ${server.native()}", server.native().none { it in setOf("turn/start", "turn/steer", "thread/queue/add") })
    }

    private suspend fun await(predicate: (PocketState) -> Boolean) = withTimeout(8_000) { repo.state.first(predicate) }
    private suspend fun open(chat: ChatEntity = kept): PocketState {
        repo.select(repo.state.value.chats.firstOrNull { it.key == chat.key } ?: chat).join()
        return await { it.selected?.key == chat.key && it.conversationLoadState == ConversationLoadState.Ready }
    }
    private fun nativeCalls(method: String) = server.calls.filter { it.method == "codex/request" && it.params.string("method") == method }
    /** Everything asked about the agent's conversation or of its runtime, by wire method. */
    private fun askedOfAgent() = server.calls.filter {
        it.params.string("runtimeId") == "claude-rt" || it.params.string("threadId") == agentKey.nativeId || it.params.string("configStoreId") == agentKey.configStoreId
    }.map { it.method }.toSet()

    @Test fun theHelloSaysThisPhoneKnowsOfAgentsAndTheListIsReadOfAHelperThatHostsThem() {
        start()
        val hello = server.calls.first { it.method == "hello" }
        assertTrue("hello.params.capabilities: ${hello.params}", hello.params.array("capabilities").any { (it as? JsonPrimitive)?.content == AgentsCapability })
        val s = repo.state.value
        assertTrue(s.hostsAgents)
        assertEquals("Codex itself is never in the list", listOf("claude", "gemini"), s.agents.map { it.id })
        assertEquals(AgentInfo("claude", "Claude Code", installed = true, online = true, runtimeId = "claude-rt", configStoreId = "claude-store"), s.agents[0])
        assertEquals(AgentInfo("gemini", "Gemini CLI", installed = false, online = false, reason = "not_installed"), s.agents[1])
        // Asked again on request, and after a start has changed what is running.
        val before = server.calls.count { it.method == "agents/list" }
        runBlocking { repo.refreshAgents().join() }
        assertEquals(before + 1, server.calls.count { it.method == "agents/list" })
    }

    @Test fun anAgentsRuntimeIsNeverOneOfCodexsAndItsConversationsAreKeptWithTheirAgent() = runBlocking<Unit> {
        start()
        val s = await { st -> st.chats.any { it.key == agentKey } }
        val theirs = s.chats.first { it.key == agentKey }
        assertEquals("claude", theirs.agent); assertEquals("claude-rt", theirs.runtimeId); assertFalse(theirs.conflict)
        assertEquals("claude", db.dao().chat(agentKey)?.agent)
        assertEquals(CodexAgent, s.chats.first { it.key == codexKey }.agent)
        val claude = s.runtimes.first { it.id == "claude-rt" }
        assertEquals("claude", claude.agent); assertEquals("Claude Code", claude.agentName); assertEquals("cli", claude.source)
        assertTrue(claude.supportsAgentMode); assertFalse(claude.isCodex)
        assertEquals(listOf("codex-rt"), sessionRuntimes(s.runtimes, SessionMode.Cli).map { it.id })
        assertEquals(listOf("codex-rt"), s.creationRuntimes(SessionMode.Cli).map { it.id })
        assertEquals(SessionMode.Cli, dev.codexpocket.app.ui.initialCreationMode(s))
        assertEquals("Claude Code", s.agentMark(theirs)); assertNull(s.agentMark(s.chats.first { it.key == codexKey }))
        assertEquals(claude, s.agentRuntime(theirs))
    }

    @Test fun aConversationWithAnAgentStartsItsRuntimeThenTheThreadThereAndIsKeptAsThatAgents() = runBlocking<Unit> {
        start(running = false)
        assertTrue(repo.state.value.runtimes.none { it.id == "claude-rt" })
        withTimeout(10_000) { repo.createWithAgent("claude", "D:/work").join() }
        assertNull(repo.state.value.actionStatus["create"]?.error)
        val ensure = server.calls.single { it.method == "runtime/ensure" }
        assertEquals("cli", ensure.params.string("source")); assertEquals("claude", ensure.params.string("agent"))
        assertNotNull("a ledger command", ensure.commandId)
        val begun = nativeCalls("thread/start").single()
        assertEquals("the runtime the computer answered with", "claude-rt", begun.params.string("runtimeId"))
        assertEquals(buildJsonObject { put("cwd", "D:/work") }, begun.params.obj("params"))
        assertNotNull(begun.commandId)
        assertTrue("the runtime first, the thread after", server.calls.indexOf(ensure) < server.calls.indexOf(begun))
        val created = ThreadKey(Computer, "claude-store", "new-agent-thread")
        val s = await { it.selected?.key == created }
        assertEquals("claude", s.selected?.agent); assertEquals("claude-rt", s.selected?.runtimeId)
        assertEquals("claude", db.dao().chat(created)?.agent)
        assertEquals(ConversationLoadState.Ready, s.conversationLoadState)
        assertTrue(s.accessAllowsSending()); assertTrue(s.ownershipVerifiedFor())
        assertEquals("what the new thread says its agent offers", "default", s.agentModesFor()?.current)
        // No project is linked and no directory made: both are Codex's.
        assertTrue(server.native().none { it.startsWith("project/") || it.startsWith("fs/") || it == "thread/name/set" })
        assertTrue("nothing of Codex's hand-over: ${askedOfAgent()}", askedOfAgent().none { it in CodexOnly })
        assertTrue(await { it.agents.first().online }.agents.first().online)
    }

    @Test fun whatTheComputerRefusesAStartWithIsSaidInTheReadersWords() = runBlocking<Unit> {
        start(running = false)
        val words = listOf(
            "agent_not_installed" to "这台电脑上没有安装 Claude Code",
            "agent_adapter_missing" to "电脑端 Pocket 需要更新后才能运行 Claude Code",
            "agent_start_failed" to "电脑已连上，但 Claude Code 没有启动起来。请在电脑上确认 Claude Code 可用后再试")
        for ((code, said) in words) {
            server.refusal = code
            withTimeout(10_000) { repo.createWithAgent("claude", "D:/work").join() }
            assertEquals(code, said, repo.state.value.actionStatus["create"]?.error)
            assertNull("no conversation was made", repo.state.value.selected)
        }
        // Any other failure is said as it always was, and Codex is never started in an agent's place.
        server.refusal = "invalid_params"
        withTimeout(10_000) { repo.createWithAgent("claude", "D:/work").join() }
        assertEquals("请求参数不符合接口要求，请更新手机版和电脑助手后重试", repo.state.value.actionStatus["create"]?.error)
        withTimeout(10_000) { repo.createWithAgent(CodexAgent, "D:/work").join() }
        assertEquals(PocketFailure.Unsupported.label, repo.state.value.actionStatus["create"]?.error)
        assertEquals(4, server.calls.count { it.method == "runtime/ensure" })
        assertTrue(server.calls.filter { it.method == "runtime/ensure" }.all { it.params.string("agent") == "claude" })
        assertTrue(nativeCalls("thread/start").isEmpty())
    }

    @Test fun whatTheAgentTakesAfterASlashIsReadWithItsThreadAndFollowedAsItChanges() = runBlocking<Unit> {
        server.commands = buildJsonArray { addJsonObject { put("name", "review"); put("description", "Review a pull request") } }
        start()
        open()
        assertEquals(listOf(AgentCommand("review", "Review a pull request")), await { it.agentCommandsFor().isNotEmpty() }.agentCommandsFor())
        // The agent lists them again whenever they change: a session just opened says them a moment after it opens.
        server.event(AgentCommandsUpdated, buildJsonObject { put("threadId", agentKey.nativeId); putJsonArray("agentCommands") {
            addJsonObject { put("name", "compact"); put("description", "Keep a summary"); put("hint", "[instructions]") }
            addJsonObject { put("name", "review"); put("description", "Review a pull request") } } })
        assertEquals(listOf("compact", "review"), await { it.agentCommandsFor().size == 2 }.agentCommandsFor().map { it.name })
        assertEquals("[instructions]", repo.state.value.agentCommandsFor().first().hint)
        server.event(AgentCommandsUpdated, buildJsonObject { put("threadId", agentKey.nativeId); put("agentCommands", buildJsonArray {}) })
        await { it.agentCommandsFor().isEmpty() }
        // Codex's conversation has none of an agent's.
        assertTrue(repo.state.value.agentCommandsFor(repo.state.value.chats.first { it.key == codexKey }).isEmpty())
    }

    @Test fun theLinksBetweenConversationsAreReadOnConnectingFollowedAsTheyChangeAndBegunFromThePhone() = runBlocking<Unit> {
        server.collab += server.link("earlier", "completed")
        start()
        assertTrue(repo.state.value.collaborates)
        assertEquals(listOf("earlier"), await { it.collab.isNotEmpty() }.collab.map { it.id })
        val codex = repo.state.value.chats.first { it.key == codexKey }
        repo.select(codex).join()
        await { it.selected?.key == codexKey }
        assertEquals("the conversation in front has the link", listOf("earlier"), repo.state.value.collabFor().map { it.id })
        // Told of a change, the link is as the computer now has it.
        server.note(CollabChanged, buildJsonObject { put("link", JsonObject(server.link("earlier", "running") + ("result" to JsonPrimitive("half way")))) })
        assertEquals("running", await { it.collab.first().status == "running" }.collab.first().status)

        // Handed on from the phone: one request, which the computer answers once the other conversation is begun.
        repo.collaborate("handoff", "claude", " go on ").join()
        val asked = server.calls.single { it.method == "collab/start" }.params
        assertEquals(buildJsonObject { put("runtimeId", "codex-rt"); put("threadId", "codex-thread"); put("agent", "claude"); put("kind", "handoff"); put("note", "go on") }, asked)
        val s = await { st -> st.collab.any { it.id == "asked" && it.status == "running" } && !st.collabPending }
        assertEquals(listOf("earlier", "asked"), s.collab.map { it.id })
        assertEquals("the notice of its start, which came first, does not undo the answer", "handed-thread", s.collab.last().to.thread)
        assertTrue("nothing was sent from the phone itself", nativeCalls("thread/start").isEmpty())
        // Refused, nothing is left pending and the reader is told.
        server.refusal = "runtime_offline"
        repo.collaborate("delegate", "claude", "look into it").join()
        assertFalse(repo.state.value.collabPending)
        assertEquals(2, repo.state.value.collab.size)
        assertNotNull(repo.state.value.actionStatus["collab"]?.error)
    }

    @Test fun aMemberGetsItsOwnModelsWithoutChangingTheLeadsCatalogOrStartingAThread() = runBlocking<Unit> {
        server.teamOps = true
        server.rooms += server.room(server.member("前端", thread = "agent-thread"))
        start()
        val codex = await { it.teamRooms.isNotEmpty() }.chats.first { it.key == codexKey }
        repo.select(codex).join()
        val lead = await { it.selected?.key == codexKey && it.modelCatalogState == ModelCatalogState.Ready }
        assertEquals(listOf("gpt"), lead.models.map { it.model })
        assertEquals(listOf("sonnet", "opus"), repo.teamModels("claude", "前端").map { it.model })
        assertEquals(buildJsonObject { put("agent", "claude"); put("roomId", "room-1"); put("member", "前端") },
            server.calls.single { it.method == TeamModelsCapability }.params)
        assertEquals(listOf("gpt"), repo.teamModels(CodexAgent, null).map { it.model })
        assertEquals(buildJsonObject { put("agent", "codex") }, server.calls.last { it.method == TeamModelsCapability }.params)
        val roles = listOf(TeamRole("前端", "claude", "opus", "web/"), TeamRole("后端"))
        repo.teamSave(roles).join()
        assertEquals(roles, repo.state.value.teamFor()!!.members.map { it.role })
        repo.teamRules(TeamRules(relay = false)).join()
        val saved = server.calls.last { it.method == "team/save" }.params.array("members")
        assertEquals("opus", saved[0].jsonObject.string("model")); assertNull(saved[1].jsonObject["model"])
        server.signedOut = true
        val error = runCatching { repo.teamModels("claude", null) }.exceptionOrNull() as AgentUnavailableException
        assertEquals("Claude Code", error.agent); assertEquals(AgentUnavailableException.AuthRequired, error.reason)
        assertEquals(lead.models, repo.state.value.models)
        assertEquals(codexKey, repo.state.value.selected?.key)
        assertTrue(nativeCalls("thread/start").isEmpty())
    }

    @Test fun aTeamIsReadOnConnectingAndWhatAddressesItsMembersGoesToThemAndNotToTheLead() = runBlocking<Unit> {
        server.rooms += server.room(server.member("前端", thread = "agent-thread"))
        start()
        assertTrue(repo.state.value.teams)
        val codex = await { st -> st.teamRooms.isNotEmpty() && st.chats.any { it.key == codexKey } }.chats.first { it.key == codexKey }
        assertEquals("a member's own conversation is not listed", listOf(codexKey), repo.state.value.listedChats().map { it.key })
        repo.select(codex).join()
        await { it.selected?.key == codexKey }
        // The member's own conversation is read beside the one it is a member of, and what it does after is kept.
        repo.followTeam()
        await { agentKey in it.memberTimelines }
        await { nativeCalls("thread/read").any { call -> call.params.obj("params").let { it.string("threadId") == "agent-thread" && it.flag("includeTurns") } } }
        server.event("item/completed", buildJsonObject { put("threadId", "agent-thread"); put("turnId", "t9")
            putJsonObject("item") { put("type", "agentMessage"); put("id", "m9"); put("text", "做好了") } })
        await { st -> st.memberTimelines[agentKey]?.items?.values?.any { it.text == "做好了" } == true }
        assertTrue("it is no part of the lead's own timeline", repo.state.value.timeline.items.values.none { it.text == "做好了" })

        // What addresses a member is the team's to send: one request, and nothing written to the lead's conversation.
        repo.editDraft("@前端 做登录页")
        await { it.draft?.text == "@前端 做登录页" }
        repo.send().join()
        val sent = server.calls.single { it.method == "team/send" }.params
        assertEquals(listOf("codex-rt", "codex-thread", "@前端 做登录页"), listOf(sent.string("runtimeId"), sent.string("threadId"), sent.string("text")))
        assertTrue(nativeCalls("turn/start").isEmpty())
        val told = await { st -> !st.teamPending && st.teamOutgoing.singleOrNull()?.dispatch == "dispatch-1" }
        assertEquals("running", told.teamFor()?.member("前端")?.status)
        assertEquals(listOf("前端"), told.teamOutgoing.single().members)
        assertTrue("the words left the composer", told.draft?.text.isNullOrBlank())
        // Told of a change, the room is as the computer now has it.
        server.note(TeamChanged, buildJsonObject { put("room", server.room(server.member("前端", thread = "agent-thread", status = "waiting"))) })
        await { it.teamFor()?.member("前端")?.status == "waiting" }

        // Seated from the phone: all of the team as it is to be. A member is stopped by its name.
        repo.teamSave(listOf(TeamRole("前端", "claude", brief = "web/"), TeamRole("后端"))).join()
        val seated = server.calls.single { it.method == "team/save" }.params
        assertEquals(listOf("codex-rt", "codex-thread"), listOf(seated.string("runtimeId"), seated.string("threadId")))
        assertEquals(listOf("前端" to "claude", "后端" to "codex"), seated["members"]!!.jsonArray.map { it.jsonObject.string("name") to it.jsonObject.string("agent") })
        assertEquals(listOf("前端", "后端"), await { it.teamFor()?.members?.size == 2 && !it.teamPending }.teamFor()!!.members.map { it.name })
        repo.teamStop("前端").join()
        assertEquals(buildJsonObject { put("roomId", "room-1"); put("member", "前端") }, server.calls.single { it.method == "team/stop" }.params)

        // The computer answered, and the member could not be started: the words stay, saying so, to be said again or taken back.
        server.memberFails = true
        repo.editDraft("@前端 改一下")
        await { it.draft?.text == "@前端 改一下" }
        repo.send().join()
        val stuck = await { st -> !st.teamPending && st.teamOutgoing.any { it.failed } }.teamOutgoing.single { it.failed }
        assertEquals("@前端 改一下", stuck.text)
        repo.followTeam()
        assertTrue("it is not forgotten with time", repo.state.value.teamOutgoing.any { it.id == stuck.id })
        server.memberFails = false
        repo.teamRetry(stuck.id).join()
        assertEquals(listOf("@前端 做登录页", "@前端 改一下", "@前端 改一下"), server.calls.filter { it.method == "team/send" }.map { it.params.string("text") })
        await { st -> !st.teamPending && st.teamOutgoing.none { it.failed } && st.teamOutgoing.none { it.id == stuck.id } }
        server.memberFails = true
        repo.editDraft("@前端 算了")
        await { it.draft?.text == "@前端 算了" }
        repo.send().join()
        val dropped = await { st -> !st.teamPending && st.teamOutgoing.any { it.failed } }.teamOutgoing.single { it.failed }
        repo.teamForget(dropped.id)
        await { st -> st.teamOutgoing.none { it.id == dropped.id } && st.draft?.text == "@前端 算了" }
        repo.editDraft("")
        await { it.draft?.text.isNullOrBlank() }
        server.memberFails = false

        // Refused, the words go back to where they were written and nothing is left on its way.
        server.refusal = "not_found"
        repo.editDraft("@前端 再来")
        await { it.draft?.text == "@前端 再来" }
        repo.send().join()
        val back = await { st -> !st.teamPending && st.teamOutgoing.none { it.text == "@前端 再来" } && st.draft?.text == "@前端 再来" }
        assertNotNull(back.actionStatus["team"]?.error)
    }

    @Test fun aMemberThatHasAsMuchWaitingAsItCanTakeIsNotSentMoreAndTheWordsStay() = runBlocking<Unit> {
        val full = JsonObject(server.member("前端", thread = "agent-thread", status = "running") + ("waiting" to JsonPrimitive(TeamQueueLimit)))
        server.rooms += server.room(full)
        start()
        val codex = await { st -> st.teamRooms.isNotEmpty() && st.chats.any { it.key == codexKey } }.chats.first { it.key == codexKey }
        repo.select(codex).join()
        await { it.selected?.key == codexKey && it.teamFor()?.member("前端")?.waiting == TeamQueueLimit }
        repo.editDraft("@前端 再加一件")
        await { it.draft?.text == "@前端 再加一件" }
        repo.send().join()
        // Said above the conversation, where the computer's own refusal is said.
        val told = await { it.error != null }
        assertEquals("前端 排队的事已经满了，等它做完一件再叫", told.error)
        repo.clearError()
        assertEquals("the words stay where they were written", "@前端 再加一件", told.draft?.text)
        assertTrue(told.teamOutgoing.isEmpty() && server.calls.none { it.method == "team/send" } && nativeCalls("turn/start").isEmpty())
        // The computer, which may know better than the phone, refuses it too: the words go back, and the reader is told why.
        server.note(TeamChanged, buildJsonObject { put("room", server.room(server.member("前端", thread = "agent-thread", status = "running"))) })
        await { it.teamFor()?.member("前端")?.waiting == 0 }
        server.refusal = "team_queue_full"
        repo.send().join()
        val back = await { st -> !st.teamPending && st.teamOutgoing.isEmpty() && st.draft?.text == "@前端 再加一件" && st.actionStatus["team"]?.error != null }
        assertEquals("这个成员排队的事已经满了，等它做完一件再叫", back.actionStatus["team"]?.error)
    }

    @Test fun whatWasSaidToAMemberThatWasThenStoppedOrUnqueuedIsNoLongerShownOnItsWay() = runBlocking<Unit> {
        server.teamOps = true
        server.rooms += server.room(server.member("前端", thread = "agent-thread"))
        start()
        val codex = await { st -> st.teamOps && st.teamRooms.isNotEmpty() && st.chats.any { it.key == codexKey } }.chats.first { it.key == codexKey }
        repo.select(codex).join()
        await { it.selected?.key == codexKey }
        suspend fun say(text: String) {
            repo.editDraft(text); await { it.draft?.text == text }
            repo.send().join()
            await { st -> !st.teamPending && st.teamOutgoing.any { it.text == text && it.dispatch != null } }
        }
        // The member as the computer next tells of it: at work or not, what it was last asked, what waits, how many turns ended.
        suspend fun told(status: String, asked: String? = "dispatch-1", queued: String? = null, turns: Int = 0) {
            var row = server.member("前端", thread = "agent-thread", status = status) + ("turns" to JsonPrimitive(turns))
            asked?.let { row = row + ("asked" to buildJsonObject { put("id", it); put("by", "user"); put("text", "x") }) }
            queued?.let { row = row + ("queued" to buildJsonArray { add(buildJsonObject { put("id", it); put("by", "user"); put("text", "x") }) }) }
            val room = JsonObject(row)
            server.note(TeamChanged, buildJsonObject { put("room", server.room(room)) })
            await { it.teamFor()?.member("前端")?.let { m -> m.status == status && m.turns == turns && m.queued.size == (if (queued == null) 0 else 1) } == true }
        }
        // At work on it, and then its turn ended: what it said tells of the words, which are kept until it is read.
        say("@前端 做登录页")
        told("running")
        told("idle", turns = 1)
        assertEquals(1, repo.state.value.teamOutgoing.size)
        // Stopped before any turn of it began: no turn will ever tell of the words, and they would say "正在叫" until too old to keep.
        say("@前端 再做一件")
        told("idle", turns = 0)
        await { st -> st.teamOutgoing.none { it.text == "@前端 再做一件" } }
        // Waiting behind another, it is on its way; taken out of what waits, it no longer is.
        say("@前端 第三件")
        told("running", asked = "other", queued = "dispatch-1", turns = 1)
        assertTrue(repo.state.value.teamOutgoing.any { it.text == "@前端 第三件" })
        told("running", asked = "other", turns = 1)
        await { st -> st.teamOutgoing.none { it.text == "@前端 第三件" } }
        // One that failed stays, to be said again or taken back.
        server.memberFails = true
        say("@前端 第四件")
        told("idle", asked = null, turns = 1)
        assertTrue(repo.state.value.teamOutgoing.single { it.text == "@前端 第四件" }.failed)
    }

    @Test fun whereTheComputerTakesItAPhoneAsksTheRestOfWhatThereIsToDoAboutATeam() = runBlocking<Unit> {
        server.teamOps = true
        server.rooms += server.room(server.member("前端", thread = "agent-thread"), server.member("评审"))
        start()
        val codex = await { st -> st.teamOps && st.teamRooms.isNotEmpty() && st.chats.any { it.key == codexKey } }.chats.first { it.key == codexKey }
        repo.select(codex).join()
        await { it.selected?.key == codexKey }
        fun asked(method: String) = server.calls.last { it.method == method }.params
        // A review is asked of a member the page chose: its name is not in the words, and whose work it is of goes with it.
        repo.teamAsk(listOf("评审"), "审一下 前端 的改动", "review", listOf("前端")).join()
        val review = asked("team/send")
        assertEquals(listOf("审一下 前端 的改动", "review"), listOf(review.string("text"), review.string("intent")))
        assertEquals(listOf("评审"), review["to"]!!.jsonArray.map { it.jsonPrimitive.content }); assertEquals(listOf("前端"), review["of"]!!.jsonArray.map { it.jsonPrimitive.content })
        await { !it.teamPending }
        assertTrue("nothing the reader was writing is touched", repo.state.value.draft?.text.isNullOrBlank())
        // Something asked of a member without a review says nothing of one.
        repo.teamAsk(listOf("前端"), "按 评审 的评审意见修改").join()
        assertNull(asked("team/send")["intent"]); assertNull(asked("team/send")["of"])
        await { !it.teamPending }
        // The rest: again, what waits dropped, a fresh conversation, what was held started or forgotten, each by the room and the member.
        repo.teamAgain("前端").join()
        assertEquals(buildJsonObject { put("roomId", "room-1"); put("member", "前端") }, asked("team/retry"))
        repo.teamUnqueue("前端", "q1").join()
        assertEquals(buildJsonObject { put("roomId", "room-1"); put("member", "前端"); put("id", "q1") }, asked("team/unqueue"))
        repo.teamUnqueue("前端").join()
        assertEquals(buildJsonObject { put("roomId", "room-1"); put("member", "前端") }, asked("team/unqueue"))
        repo.teamReset("前端").join()
        assertEquals(buildJsonObject { put("roomId", "room-1"); put("member", "前端") }, asked("team/reset"))
        repo.teamHeld("h1", start = true).join()
        assertEquals(buildJsonObject { put("roomId", "room-1"); put("id", "h1"); put("start", true) }, asked("team/held"))
        repo.teamHeld(start = false).join()
        assertEquals(buildJsonObject { put("roomId", "room-1"); put("start", false) }, asked("team/held"))
        // The rules go with the members as they stand; several are stopped one by one, and nobody else.
        repo.teamRules(TeamRules(relay = false, depth = 3)).join()
        val saved = asked("team/save")
        assertEquals(buildJsonObject { put("delegate", true); put("relay", false); put("conclude", true); put("depth", 3) }, saved["rules"])
        assertEquals(listOf("前端"), saved["members"]!!.jsonArray.map { it.jsonObject.string("name") })
        await { !it.teamPending }
        repo.teamStop(listOf("前端", "评审")).join()
        assertEquals(listOf("前端", "评审"), server.calls.filter { it.method == "team/stop" }.map { it.params.string("member") })
    }

    @Test fun aComputerThatKeepsNoRulesIsAskedForNoneAndNothingItDoesNotTake() = runBlocking<Unit> {
        server.rooms += server.room(server.member("前端", thread = "agent-thread"))
        start()
        val codex = await { st -> st.teamRooms.isNotEmpty() && st.chats.any { it.key == codexKey } }.chats.first { it.key == codexKey }
        assertFalse(repo.state.value.teamOps)
        repo.select(codex).join()
        await { it.selected?.key == codexKey }
        repo.teamAsk(listOf("前端"), "审一下", "review").join()
        assertTrue("a send it would not understand is not sent", server.calls.none { it.method == "team/send" })
        repo.teamSave(listOf(TeamRole("前端", "claude")), TeamRules(depth = 1)).join()
        assertNull(server.calls.single { it.method == "team/save" }.params["rules"])
    }

    @Test fun anAgentsBackgroundProgramIsStoppedFromThePhoneUnlessItIsAtWork() = runBlocking<Unit> {
        start()
        val said = CopyOnWriteArrayList<String>()
        val listening = launch(Dispatchers.Unconfined) { repo.alerts.collect { said += it } }
        server.busy = true
        repo.stopAgent("claude").join()
        assertEquals(listOf("Claude Code 正在工作，等这一轮结束后再停"), said.toList())
        assertTrue(repo.state.value.agents.first().online)
        server.busy = false
        repo.stopAgent("claude").join()
        assertEquals("已停止 Claude Code 的后台；再发消息时会重新启动", said.last())
        assertEquals(listOf(buildJsonObject { put("agent", "claude") }), server.calls.filter { it.method == "agents/stop" }.map { it.params }.distinct())
        assertFalse("what is running is read again", await { !it.agents.first().online }.agents.first().online)
        listening.cancel()
    }

    @Test fun anAgentNobodyIsSignedInToIsSaidSoByNameWhereTheThreadFindsItOut() = runBlocking<Unit> {
        // Its Host starts all the same: beginning the thread is what the computer refuses.
        start(running = false)
        server.signedOut = true
        withTimeout(10_000) { repo.createWithAgent("claude", "D:/work").join() }
        assertEquals("电脑上的 Claude Code 还没有登录。请先在电脑上登录，再回来重试", repo.state.value.actionStatus["create"]?.error)
        assertNull("no conversation was made", repo.state.value.selected)
        assertEquals(1, server.calls.count { it.method == "runtime/ensure" }); assertEquals(1, nativeCalls("thread/start").size)
        // The computer's list knows only that the Host runs: the phone remembers what it was told, for the page that offers the agent.
        assertEquals(AgentUnavailableException.AuthRequired, await { it.agents.first().reason != null }.agents.first().reason)
        repo.refreshAgents().join()
        assertEquals(AgentUnavailableException.AuthRequired, repo.state.value.agents.first().reason)
        // Signed in on the computer since: the next start goes through, and nothing is said against the agent any more.
        server.signedOut = false
        withTimeout(10_000) { repo.createWithAgent("claude", "D:/work").join() }
        assertNull(repo.state.value.actionStatus["create"]?.error)
        assertNull(await { it.agents.first().reason == null }.agents.first().reason)
        assertEquals("claude", await { it.selected != null }.selected?.agent)
    }

    @Test fun aConversationInFrontWhoseAgentWasSignedOutSaysSoWithItsAgentsName() = runBlocking<Unit> {
        start()
        open()
        server.signedOut = true
        withTimeout(10_000) { repo.resume().join() }
        assertEquals("电脑上的 Claude Code 还没有登录。请先在电脑上登录，再回来重试", repo.state.value.error)
        assertEquals(1, nativeCalls("thread/resume").size)
    }

    @Test fun openingAnAgentsConversationAsksNothingOfCodexsHandOverAndReadsItsModesAndModels() = runBlocking<Unit> {
        start()
        open()
        val observation = repo.observeConversation(agentKey)
        val s = await { it.agentModesFor() != null && it.modelCatalogState == ModelCatalogState.Ready }
        assertEquals("default", s.agentModesFor()?.current)
        assertEquals(listOf("default", "plan", "bypassPermissions"), s.agentModesFor()?.available?.map { it.id })
        assertEquals("Asks before it acts", s.agentModesFor()?.currentMode?.description)
        assertTrue(s.canSetAgentMode()); assertTrue(s.accessAllowsSending())
        assertEquals("the agent's own models, read through its runtime", listOf("sonnet", "opus"), s.models.map { it.model })
        assertTrue(nativeCalls("model/list").all { it.params.string("runtimeId") == "claude-rt" })
        // The observer of the visible conversation gets its turns too before anything is concluded.
        delay(1_200)
        observation.cancelAndJoin()
        val asked = askedOfAgent()
        assertTrue("asked of the agent: $asked", asked.none { it in CodexOnly })
        assertTrue(asked.containsAll(setOf("codex/request", "thread/settings/read")))
        assertTrue(server.native().none { it in setOf("thread/turns/list", "thread/goal/get", "thread/queue/list", "collaborationMode/list") })
        assertNull(repo.state.value.threadAccess[agentKey]); assertNull(repo.state.value.conversationRecovery[agentKey])
        assertEquals("unknown", repo.state.value.permissions.status)
    }

    @Test fun anotherModeIsAskedForAsAMutationAndTheAgentsOwnNoticeSaysWhatItIs() = runBlocking<Unit> {
        start()
        open()
        await { it.agentModesFor()?.current == "default" }
        withTimeout(10_000) { repo.setAgentMode("plan").join() }
        val update = nativeCalls("thread/settings/update").single()
        assertEquals("claude-rt", update.params.string("runtimeId"))
        assertEquals(buildJsonObject { put("agentMode", "plan"); put("threadId", "agent-thread") }, update.params.obj("params"))
        assertNotNull("sent through the command ledger, like the switch to Fast", update.commandId)
        val changed = await { it.agentModesFor()?.current == "plan" && it.agentModePending.isEmpty() }
        assertEquals("Plan Mode", changed.agentModesFor()?.currentMode?.name)
        assertEquals("accepted", db.dao().command(update.commandId!!)?.status)
        assertNull(changed.error)
        // The agent leaves its plan by itself: the phone is told, and asks nothing.
        server.event("thread/agentMode/updated", buildJsonObject { put("threadId", "agent-thread"); put("agentModes", server.modes("bypassPermissions")) })
        val own = await { it.agentModesFor()?.current == "bypassPermissions" }
        assertTrue(own.agentModesFor()!!.currentMode!!.skipsConfirmation)
        // Neither the mode in force nor one the agent does not offer is asked for.
        repo.setAgentMode("bypassPermissions").join(); repo.setAgentMode("nonsense").join()
        assertEquals(1, nativeCalls("thread/settings/update").size)
        // An agent that stops offering modes has none; a notice about another conversation changes nothing here.
        server.event("thread/agentMode/updated", buildJsonObject { put("threadId", "elsewhere"); put("agentModes", server.modes("plan")) })
        server.event("thread/agentMode/updated", buildJsonObject { put("threadId", "agent-thread") })
        assertNull(await { it.agentModesFor() == null }.agentModesFor())
        assertFalse(repo.state.value.agentModes.keys.any { it.nativeId == "elsewhere" })
    }

    @Test fun whereTheNoticeDoesNotComeTheThreadIsReadAndARefusalChangesNothing() = runBlocking<Unit> {
        start()
        open()
        await { it.agentModesFor()?.current == "default" }
        server.announce = false
        val reads = nativeCalls("thread/read").size
        withTimeout(10_000) { repo.setAgentMode("plan").join() }
        assertEquals("plan", repo.state.value.agentModesFor()?.current)
        val read = nativeCalls("thread/read").drop(reads).single()
        assertEquals(buildJsonObject { put("threadId", "agent-thread"); put("includeTurns", false) }, read.params.obj("params"))
        assertTrue(repo.state.value.agentModePending.isEmpty())
        // Refused by the computer: said, and the mode shown stays the one in force. (The command just answered is
        // still on its way out of the list of unanswered ones, which is read off the database.)
        await { it.canSetAgentMode() }
        server.refuseMode = true
        withTimeout(10_000) { repo.setAgentMode("default").join() }
        val refused = repo.state.value
        assertEquals("plan", refused.agentModesFor()?.current)
        assertNotNull(refused.error); assertTrue(refused.agentModePending.isEmpty()); assertTrue(refused.canSetAgentMode())
        assertEquals("rejected", db.dao().command(nativeCalls("thread/settings/update").last().commandId!!)?.status)
    }

    @Test fun resumingAnswersWithTheThreadAndSoWithItsModes() = runBlocking<Unit> {
        start()
        open()
        await { it.agentModesFor()?.current == "default" }
        // The read that follows a resume fails here, so what is held can only have come from the resume's own answer.
        server.resumed = server.modes("plan"); server.failRead = true
        withTimeout(10_000) { repo.resume().join() }
        assertEquals(1, nativeCalls("thread/resume").size)
        assertEquals("plan", repo.state.value.agentModesFor()?.current)
        server.failRead = false
        withTimeout(10_000) { repo.reloadConversation().join() }
        assertEquals("read again with the thread", "default", await { it.conversationLoadState == ConversationLoadState.Ready }.agentModesFor()?.current)
    }

    @Test fun aConversationWhoseAgentIsNotRunningHasItStartedAndIsFoundInItsOwnRuntimeAgain() = runBlocking<Unit> {
        start(running = false, seed = listOf(kept.copy(runtimeId = "claude-rt-of-yesterday")))
        repo.select(repo.state.value.chats.first { it.key == agentKey }).join()
        val s = await { it.selected?.key == agentKey && it.conversationLoadState == ConversationLoadState.Ready }
        assertEquals("claude-rt", s.selected?.runtimeId); assertEquals("claude-rt", db.dao().chat(agentKey)?.runtimeId)
        val ensure = server.calls.single { it.method == "runtime/ensure" }
        assertEquals("cli", ensure.params.string("source")); assertEquals("claude", ensure.params.string("agent"))
        assertEquals("default", await { it.agentModesFor() != null }.agentModesFor()?.current)
        assertTrue("found where it lives, with nothing of Codex's recovery: ${server.calls.map { it.method }.toSet()}",
            server.calls.none { it.method in CodexOnly })
    }

    @Test fun anAgentThatCannotBeStartedIsSaidSoAndReloadingAsksTheComputerAgain() = runBlocking<Unit> {
        server.refusal = "agent_start_failed"
        start(running = false, seed = listOf(kept))
        repo.select(repo.state.value.chats.first { it.key == agentKey }).join()
        val failed = await { it.selected?.key == agentKey && it.conversationLoadState == ConversationLoadState.Failed }
        assertEquals("电脑已连上，但 Claude Code 没有启动起来。请在电脑上确认 Claude Code 可用后再试", failed.conversationLoadError)
        assertEquals(1, server.calls.count { it.method == "runtime/ensure" })
        // Opening it again on the same connection does not ask the computer a second time by itself...
        repo.select(failed.selected!!).join()
        assertEquals(1, server.calls.count { it.method == "runtime/ensure" })
        assertEquals("电脑已连上，但 Claude Code 没有启动起来。请在电脑上确认 Claude Code 可用后再试",
            await { it.conversationLoadState == ConversationLoadState.Failed }.conversationLoadError)
        // ...the reader's "read again" does, and the conversation opens once the agent starts.
        server.refusal = null
        withTimeout(10_000) { repo.reloadConversation().join() }
        val opened = await { it.selected?.key == agentKey && it.conversationLoadState == ConversationLoadState.Ready }
        assertEquals(2, server.calls.count { it.method == "runtime/ensure" })
        assertNull(opened.conversationLoadError); assertTrue(opened.accessAllowsSending())
        assertTrue(server.calls.none { it.method in CodexOnly })
    }

    @Test fun codexsOwnConversationIsOpenedAsItAlwaysWasBesideAnAgents() = runBlocking<Unit> {
        start()
        val codex = repo.state.value.chats.first { it.key == codexKey }
        open(codex)
        val s = await { it.accessFor() != null }
        assertTrue(s.selected!!.isCodex); assertNull(s.agentModesFor()); assertFalse(s.canSetAgentMode())
        assertTrue(server.calls.any { it.method == "thread/access/read" && it.params.string("threadId") == "codex-thread" })
        assertTrue(server.calls.any { it.method == "thread/permissions/read" && it.params.string("runtimeId") == "codex-rt" })
        repo.setAgentMode("plan").join()
        assertTrue(nativeCalls("thread/settings/update").isEmpty())
    }

    private data class Call(val method: String, val params: JsonObject, val commandId: String?)

    /** The computer: Codex's CLI runtime, and Claude Code's Host once it is attached. */
    private class Fixture {
        val calls = CopyOnWriteArrayList<Call>()
        private val links = CopyOnWriteArrayList<Link>()
        private val sequence = AtomicLong()
        @Volatile var agentRunning = true
        /** The code the computer refuses to start the agent with. */
        @Volatile var refusal: String? = null
        /** Nobody is signed in to the agent: its Host answers, and a thread can be neither begun nor loaded. */
        @Volatile var signedOut = false
        @Volatile var current: String? = "default"
        /** Whether the adapter's notice of a changed mode reaches the phone. */
        @Volatile var announce = true
        @Volatile var refuseMode = false
        @Volatile var failRead = false
        /** What `thread/resume` says the modes are, where that is not what `thread/read` says. */
        @Volatile var resumed: JsonObject? = null
        /** What the agent's sessions take after a slash, as its threads say it. */
        @Volatile var commands: JsonArray? = null
        /** The links the computer keeps, as `collab/list` gives them. */
        val collab = CopyOnWriteArrayList<JsonObject>()
        /** The conversations with a team, as `team/list` gives them. */
        val rooms = CopyOnWriteArrayList<JsonObject>()
        /** The member a message is for cannot be started. */
        @Volatile var memberFails = false
        /** The computer keeps a team's rules and takes the rest of what a phone asks about a member (`team.v2`). */
        @Volatile var teamOps = false
        fun member(name: String, agent: String = "claude", thread: String = "", status: String = "idle") = buildJsonObject {
            put("name", name); put("agent", agent); put("agentName", if (agent == "claude") "Claude Code" else "Codex"); put("brief", "")
            put("store", if (thread.isEmpty()) "" else "claude-store"); put("thread", thread); put("status", status); put("waiting", 0)
        }
        fun room(vararg members: JsonObject) = buildJsonObject {
            put("id", "room-1"); putJsonObject("lead") { put("store", "store"); put("thread", "codex-thread"); put("agent", "codex"); put("name", "Codex") }
            put("cwd", "D:/work"); put("title", "Codex thread"); put("members", JsonArray(members.toList())); put("updatedAt", 9)
        }
        /** The agent has a turn under way: its background program cannot be stopped. */
        @Volatile var busy = false

        fun native() = calls.filter { it.method == "codex/request" }.map { it.params.string("method") }
        fun connection() = Link().also { links += it }
        fun modes(current: String?) = pocketJson.parseToJsonElement("""{"current":null,"available":[
            {"id":"default","name":"Default","description":"Asks before it acts"},
            {"id":"plan","name":"Plan Mode","description":"Plans before it edits"},
            {"id":"bypassPermissions","name":"Bypass Permissions","description":"Never asks"}]}""").jsonObject
            .let { JsonObject(it + ("current" to (current?.let(::JsonPrimitive) ?: JsonNull))) }
        private fun cursor() = buildJsonObject { put("epoch", "agents-epoch"); put("sequence", sequence.get()) }
        private fun names(vararg values: String) = buildJsonArray { values.forEach { add(it) } }
        private fun runtimes() = buildJsonArray {
            add(buildJsonObject {
                put("id", "codex-rt"); put("source", "cli"); put("version", "0.172.0"); put("configStoreId", "store"); put("online", true)
                put("loadedThreadIds", names("codex-thread")); put("capabilities", names("thread/start", "thread/read", "model/list"))
            })
            if (agentRunning) add(buildJsonObject {
                put("id", "claude-rt"); put("source", "cli"); put("version", "unknown"); put("configStoreId", "claude-store"); put("online", true)
                put("agent", "claude"); put("agentName", "Claude Code")
                put("role", buildJsonObject { put("kind", "agentHost"); put("agent", "claude"); put("name", "Claude Code") })
                put("loadedThreadIds", names("agent-thread"))
                put("capabilities", names("thread/start", "thread/read", "thread/list", "thread/loaded/list", "thread/resume", "thread/unsubscribe", "thread/name/set",
                    "thread/archive", "thread/unarchive", "turn/start", "turn/interrupt", "model/list", "thread/settings/update", "thread/settings/read",
                    "thread/media/read", "thread/context/read", "workspace/list", "workspace/read"))
                put("capabilityFields", buildJsonObject { put("thread/start", names("cwd", "model")); put("thread/settings/update", names("threadId", "agentMode")) })
            })
        }
        private fun thread(id: String, agent: Boolean, modes: JsonObject? = modes(current)) = buildJsonObject {
            put("id", id); put("name", id); put("cwd", "D:/work"); put("status", buildJsonObject { put("type", "idle") }); put("turns", buildJsonArray {})
            if (agent && modes != null) put("agentModes", modes)
            if (agent) commands?.let { put("agentCommands", it) }
        }
        fun link(id: String, status: String, to: String = "handed-thread") = buildJsonObject {
            put("id", id); put("kind", "handoff"); put("by", "user"); put("note", "go on"); put("status", status); put("createdAt", 5); put("updatedAt", 5)
            putJsonObject("from") { put("store", "store"); put("thread", "codex-thread"); put("agent", "codex"); put("name", "Codex"); put("title", "Codex thread") }
            putJsonObject("to") { put("store", "claude-store"); put("thread", to); put("agent", "claude"); put("name", "Claude Code"); put("title", "Codex thread") }
        }
        /** A notification of the helper's own, not an event of a runtime. */
        suspend fun note(method: String, params: JsonObject) = links.last().notes.send(buildJsonObject { put("method", method); put("params", params) })
        suspend fun event(method: String, params: JsonObject) {
            val at = buildJsonObject { put("epoch", "agents-epoch"); put("sequence", sequence.incrementAndGet()) }
            links.last().notes.send(buildJsonObject { put("method", "codex/event"); put("params", buildJsonObject {
                put("runtimeId", "claude-rt"); put("cursor", at); put("event", buildJsonObject { put("method", method); put("params", params) })
            }) })
        }

        inner class Link : PocketConnection {
            override val state = MutableStateFlow(LinkState.OFFLINE)
            val notes = Channel<JsonObject>(Channel.UNLIMITED)
            override val notifications = notes.receiveAsFlow()
            override suspend fun connect(config: ConnectionConfig) { state.value = LinkState.ONLINE }
            override fun close() { state.value = LinkState.OFFLINE; notes.close() }
            override suspend fun request(method: String, params: JsonObject, commandId: String?, timeoutMillis: Long): JsonElement {
                calls += Call(method, params, commandId)
                val id = params.string("threadId")
                return when (method) {
                    "hello" -> buildJsonObject {
                        put("protocol", 1); put("computerId", Computer); put("runtimes", runtimes())
                        put("capabilities", names(*listOfNotNull(AgentsCapability, CollabCapability, TeamCapability, TeamOpsCapability.takeIf { teamOps }, TeamModelsCapability.takeIf { teamOps }, AgentStopCapability, "runtime/ensure",
                            "runtime.ensure.cli", "thread/access/read", "thread/access/update", "thread/permissions/read", "threads/history/read", "threads/takeover", "threads/control/read").toTypedArray()))
                    }
                    "sync" -> buildJsonObject { put("events", buildJsonArray {}); put("pendingRequests", buildJsonArray {})
                        put("cursors", buildJsonObject { put("codex-rt", cursor()); put("claude-rt", cursor()) }) }
                    "runtimes/list" -> buildJsonObject { put("data", runtimes()) }
                    "threads/list" -> buildJsonObject { put("nextCursor", JsonNull); put("data", buildJsonArray { if (!params.flag("archived")) {
                        add(buildJsonObject { put("id", "codex-thread"); put("runtimeId", "codex-rt"); put("configStoreId", "store"); put("source", "cli"); put("name", "Codex thread") })
                        // An agent's conversations are listed only while its Host is attached.
                        if (agentRunning) add(buildJsonObject { put("id", "agent-thread"); put("runtimeId", "claude-rt"); put("configStoreId", "claude-store")
                            put("source", "cli"); put("preferredMode", "cli"); put("agent", "claude"); put("name", "Agent thread"); put("conflict", true) })
                    } }) }
                    "agents/list" -> buildJsonObject { put("data", buildJsonArray {
                        add(buildJsonObject { put("id", "claude"); put("name", "Claude Code"); put("installed", true); put("online", agentRunning)
                            put("runtimeId", if (agentRunning) JsonPrimitive("claude-rt") else JsonNull)
                            put("configStoreId", if (agentRunning) JsonPrimitive("claude-store") else JsonNull); put("reason", JsonNull) })
                        add(buildJsonObject { put("id", "gemini"); put("name", "Gemini CLI"); put("installed", false); put("online", false); put("reason", "not_installed") })
                        add(buildJsonObject { put("id", "codex"); put("name", "Codex"); put("installed", true); put("online", true) })
                    }) }
                    "runtime/ensure" -> {
                        check(commandId != null && params.string("commandId") == commandId) { "runtime/ensure is a ledger command" }
                        check(params.string("agent") == "claude") { "Only the agent is ever started here: $params" }
                        refusal?.let { throw WireException(it, "refused") }
                        agentRunning = true
                        buildJsonObject { put("phase", "ready"); put("runtimeId", "claude-rt"); put("configStoreId", "claude-store"); put("source", "cli"); put("agent", "claude") }
                    }
                    "thread/access/read" -> buildJsonObject { put("mode", "cli"); put("source", "cli"); put("ownerRuntimeId", "codex-rt"); put("phase", "ready"); put("canSend", true) }
                    "thread/settings/read" -> buildJsonObject { put("runtimeId", params.string("runtimeId")); put("threadId", id); put("known", false); put("settings", buildJsonObject {}) }
                    "thread/context/read" -> buildJsonObject { put("runtimeId", params.string("runtimeId")); put("threadId", id); put("status", "unsupported") }
                    "thread/permissions/read" -> buildJsonObject { put("runtimeId", params.string("runtimeId")); put("threadId", id); put("status", "unsupported") }
                    "codex/request" -> native(params.string("runtimeId") == "claude-rt", params.string("method"), params.obj("params"), commandId)
                    "collab/list" -> buildJsonObject { put("data", JsonArray(collab.toList())) }
                    // The computer begins the other conversation itself and answers with the link as it then stands.
                    "collab/start" -> {
                        check(timeoutMillis >= 60_000) { "Beginning a conversation may take longer than a read" }
                        refusal?.let { throw WireException(it, "refused") }
                        val begun = link("asked", "running").also { collab += it }
                        note(CollabChanged, buildJsonObject { put("link", link("asked", "starting", to = "")) })
                        buildJsonObject { put("link", begun) }
                    }
                    "team/list" -> buildJsonObject { put("rooms", JsonArray(rooms.toList())); put("templates", buildJsonArray {}) }
                    // The computer starts the members itself and answers with the room as it then stands.
                    "team/send" -> {
                        check(timeoutMillis >= 60_000) { "Starting members may take longer than a read" }
                        refusal?.let { throw WireException(it, "refused") }
                        // A team.v2 computer says what the member was started with: the dispatch, until something else is asked of it.
                        val begun = member("前端", thread = "agent-thread", status = if (memberFails) "failed" else "running")
                        val told = if (teamOps && !memberFails) JsonObject(begun + ("asked" to buildJsonObject { put("id", "dispatch-1"); put("by", "user"); put("text", params.string("text")) })) else begun
                        buildJsonObject { put("room", room(told)); put("dispatch", "dispatch-1"); put("members", names("前端")) }
                    }
                    TeamModelsCapability -> {
                        val agent = params.string("agent")
                        if (signedOut && agent == "claude") throw WireException("agent_auth_required", "Signed out")
                        val catalog = native(agent == "claude", "model/list", buildJsonObject {}, null).jsonObject
                        buildJsonObject { put("agent", agent); put("data", catalog.array("data")) }
                    }
                    "team/save" -> buildJsonObject { put("room", room(*params.array("members").map {
                        JsonObject(member(it.jsonObject.string("name"), it.jsonObject.string("agent")) + it.jsonObject)
                    }.toTypedArray())) }
                    "team/stop", "team/retry", "team/unqueue", "team/reset", "team/held" -> buildJsonObject { put("room", room(member("前端", thread = "agent-thread"))) }
                    "agents/stop" -> {
                        if (busy) throw WireException("agent_busy", "The agent is at work")
                        agentRunning = false
                        buildJsonObject { put("stopped", true) }
                    }
                    else -> buildJsonObject {}
                }
            }
        }

        /** What a runtime's own app-server answers: Codex's, or the adapter's subset for the agent. */
        private suspend fun native(agent: Boolean, method: String, params: JsonObject, commandId: String?): JsonElement {
            val id = params.string("threadId")
            return when (method) {
                "thread/start" -> {
                    check(commandId != null && agent) { "Only the agent's conversation is created here" }
                    if (signedOut) throw WireException("agent_auth_required", "Nobody is signed in to this agent on the computer; sign in there first")
                    buildJsonObject { put("thread", thread("new-agent-thread", true)) }
                }
                "thread/read" -> {
                    if (failRead) throw WireException("timeout", "The agent did not answer")
                    buildJsonObject { put("thread", thread(id, agent)); put("pocketCursor", cursor()) }
                }
                "thread/resume" -> {
                    check(commandId != null && agent)
                    if (signedOut) throw WireException("agent_auth_required", "Nobody is signed in to this agent on the computer; sign in there first")
                    buildJsonObject { put("thread", thread(id, true, resumed ?: modes(current))) }
                }
                "thread/settings/update" -> {
                    check(commandId != null && agent) { "A mode is another agent's, and changing it is a mutation" }
                    if (refuseMode) throw WireException("invalid_params", "Claude Code has no mode named that")
                    current = params.string("agentMode")
                    if (announce) event("thread/agentMode/updated", buildJsonObject { put("threadId", id); put("agentModes", modes(current)) })
                    buildJsonObject {}
                }
                "model/list" -> buildJsonObject { put("nextCursor", JsonNull); put("data", buildJsonArray {
                    if (agent) listOf("sonnet" to "Sonnet", "opus" to "Opus").forEachIndexed { index, (model, name) -> add(buildJsonObject {
                        put("id", model); put("model", model); put("displayName", name); put("isDefault", index == 0); put("hidden", false)
                        put("supportedReasoningEfforts", buildJsonArray {}); put("defaultReasoningEffort", JsonNull); put("inputModalities", names("text", "image"))
                    }) } else add(buildJsonObject { put("id", "gpt"); put("model", "gpt"); put("displayName", "Codex model"); put("isDefault", true) })
                }) }
                else -> error("Unexpected native request: $method")
            }
        }
    }

    private companion object {
        const val Computer = "agents-computer"
        /** What is asked only about a conversation of Codex's: hand-over, saved history, take-over, permissions, quota, edits. */
        val CodexOnly = setOf("thread/access/read", "thread/access/update", "thread/access/cancel", "threads/history/read", "threads/takeover",
            "threads/takeover/status", "threads/control/read", "threads/settings/read", "threads/catalog/read", "thread/permissions/read",
            "thread/permissions/update", "thread/edit/prepare", "quota/sources", "quota/read", "extensions/list")
    }
}
