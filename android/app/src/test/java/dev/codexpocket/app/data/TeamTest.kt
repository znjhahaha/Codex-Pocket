package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

/**
 * A conversation with a team in it, as the phone reads it: the room as the computer keeps it, whom a message
 * addresses, and the members' own turns set among the rows of the conversation they are members of.
 */
class TeamTest {
    private val codex = RuntimeInfo("codex-rt", "cli", "0.172.0", "store", true, setOf("c"), setOf("thread/read", "turn/start"))
    private val claude = RuntimeInfo("claude-rt", "cli", "unknown", "claude-store", true, setOf("a"), setOf("thread/read", "turn/start"),
        role = "agentHost", agent = "claude", agentName = "Claude Code")
    private val lead = ChatEntity(ThreadKey("pc", "store", "c"), "codex-rt", "cli", "修复登录页", "", "D:/work", 0, "idle", false)
    private val own = ChatEntity(ThreadKey("pc", "claude-store", "a"), "claude-rt", "cli", "修复登录页 · 前端", "", "D:/work", 0, "idle", false, agent = "claude")
    private fun member(name: String, agent: String = "claude", thread: String = "", status: String = "idle", waiting: Int = 0) = buildJsonObject {
        put("name", name); put("agent", agent); put("agentName", if (agent == "claude") "Claude Code" else "Codex"); put("model", JsonNull); put("brief", "web/ only")
        put("store", if (thread.isEmpty()) "" else if (agent == "claude") "claude-store" else "store"); put("thread", thread); put("status", status)
        put("turn", JsonNull); put("error", JsonNull); put("waiting", waiting)
    }
    private fun room(vararg members: JsonObject, id: String = "r1", notice: String? = null) = buildJsonObject {
        put("id", id); putJsonObject("lead") { put("store", "store"); put("thread", "c"); put("agent", "codex"); put("name", "Codex") }
        put("cwd", "D:/work"); put("title", "修复登录页"); put("members", JsonArray(members.toList())); put("notice", notice?.let(::JsonPrimitive) ?: JsonNull); put("updatedAt", 7)
    }
    private fun state(chat: ChatEntity?, rooms: List<TeamRoom> = emptyList()) = PocketState(initialized = true, paired = true, online = true, computerId = "pc",
        runtimes = listOf(codex, claude), capabilities = setOf(AgentsCapability, TeamCapability), chats = listOf(lead, own), selected = chat, teamRooms = rooms)

    @Test fun aRoomIsReadAsTheComputerKeepsItAndItsMembersOwnConversationsAreNotListed() {
        val read = TeamRoom.from(room(member("前端", thread = "a", status = "running", waiting = 2), member("后端", "codex")))!!
        assertEquals(listOf("前端", "后端"), read.members.map { it.name })
        val front = read.member("前端")!!
        assertTrue(front.begun && front.busy); assertEquals(2, front.waiting); assertEquals(own.key, front.key("pc"))
        assertEquals(TeamRole("前端", "claude", null, "web/ only"), front.role)
        assertFalse(read.member("后端")!!.begun); assertEquals("Codex", read.member("后端")!!.agentName)
        assertTrue(read.leads(lead)); assertFalse(read.leads(own)); assertEquals(listOf(front), read.working)
        assertNull(TeamRoom.from(JsonPrimitive("room"))); assertNull(TeamRoom.from(buildJsonObject { put("title", "no id") }))

        val s = state(lead, listOf(read))
        assertEquals(read, s.teamFor()); assertNull(s.teamFor(own)); assertNull(state(null, listOf(read)).teamFor())
        assertEquals(setOf(own.key), s.teamMemberKeys())
        assertEquals("a member's own conversation leads back to the one it is a member of", read, s.teamOf(own.key)); assertNull(s.teamOf(lead.key))
        assertEquals("前端 · 修复登录页", state(own, listOf(read)).memberTitle()); assertNull(s.memberTitle()); assertNull(state(own).memberTitle())
        // What Pocket put ahead of a message is not a name, where Codex made a title of it.
        assertEquals("", " <pocket-context kind=\"team\" by=\"us".shownTitle()); assertEquals("修复登录页", "修复登录页".shownTitle())
        assertEquals("a member's own conversation is read in the one it is a member of", listOf(lead), s.listedChats())
        assertEquals(listOf(lead, own), state(lead).listedChats())
        // Told again, a room is as the computer now has it; one taken out of its conversation is gone; a new one is added.
        val idle = room(member("前端", thread = "a"), notice = "chain_limit")
        assertEquals(listOf("chain_limit"), listOf(read).holding(idle).map { it.notice })
        assertTrue(listOf(read).holding(buildJsonObject { put("id", "r1"); put("removed", true) }).isEmpty())
        assertEquals(listOf("r1", "r2"), listOf(read).holding(room(member("评审"), id = "r2")).map { it.id })
        assertEquals(listOf(read), listOf(read).holding(JsonNull))
    }

    @Test fun aTeamCanBeSeatedOnlyWhereTheComputerKeepsTeamsAndTheConversationIsItsOwn() {
        val seated = TeamRoom.from(room(member("前端", thread = "a")))!!
        assertTrue(state(lead).canTeam()); assertTrue(state(lead, listOf(seated)).canTeam())
        assertFalse("a member's own conversation has no team of its own", state(own, listOf(seated)).canTeam())
        assertFalse(state(lead).copy(capabilities = setOf(AgentsCapability)).canTeam())
        assertFalse(state(lead).copy(capabilities = setOf(TeamCapability)).canTeam())
        assertFalse(state(lead).copy(online = false).canTeam()); assertFalse(state(lead).copy(teamPending = true).canTeam())
        assertFalse(state(lead.copy(archived = true)).canTeam()); assertFalse(state(lead).copy(runtimes = listOf(claude)).canTeam()); assertFalse(state(null).canTeam())
        assertTrue("one of Codex's shown from what was saved", state(lead.copy(runtimeId = "history:store")).canTeam())
        // A name is one word that can stand after an @.
        listOf("前端", "QA", "back-end", "测试2").forEach { assertTrue(it, TeamRole.validName(it)) }
        listOf("", "前 端", "@前端", "前端,后端", "lead", "User", "名".repeat(25), "a\"b").forEach { assertFalse(it, TeamRole.validName(it)) }
        assertEquals(buildJsonObject { put("name", "前端"); put("agent", "claude"); put("brief", "web") }, TeamRole(" 前端 ", "claude", " ", " web ").json())
    }

    @Test fun aMessageAddressesTheMembersItNamesAnywhereButInCode() {
        val names = listOf("前端", "后端", "QA", "前端测试")
        fun said(text: String) = TeamMentions.addressed(text, names)
        assertEquals(listOf("前端", "后端"), said("@前端 做登录页，@后端 出接口"))
        assertEquals(listOf("前端"), said("请@前端做登录页"))
        assertEquals("the longer name is the one meant", listOf("前端测试"), said("@前端测试 跑一遍"))
        assertEquals(listOf("QA"), said("@qa check it, mail me at a@QA.dev, see `@后端` and @QAs"))
        assertEquals(emptyList<String>(), said("```\n@前端\n```\n没有人"))
        assertEquals(listOf("前端"), said("@前端 @前端 两次"))
        assertEquals(emptyList<String>(), said("没有叫谁")); assertEquals(emptyList<String>(), TeamMentions.addressed("@前端", emptyList()))
        assertEquals("做登录页，出接口", TeamMentions.without("@前端 做登录页，@后端 出接口", names))
    }

    private fun item(turn: String, id: String, type: String, text: String) = TimelineItem(turn, id, type, text, complete = true)
    private fun row(item: TimelineItem) = TranscriptRow(item.key, if (item.type == "userMessage") TranscriptKind.User else TranscriptKind.Answer, listOf(item))
    private fun asked(dispatch: String, by: String, member: String, words: String) =
        "<pocket-context kind=\"team\" dispatch=\"$dispatch\" by=\"$by\" member=\"$member\" from=\"x\" agent=\"user\" title=\"修复登录页\">\nYou are 「$member」…\n</pocket-context>\n\n$words"

    @Test fun membersTurnsStandAmongTheLeadsRowsInTheOrderTheyBeganAndTheReadersWordsAreShownOnce() {
        val back = ChatEntity(ThreadKey("pc", "store", "b"), "codex-rt", "cli", "后端", "", "D:/work", 0, "idle", false)
        val team = TeamRoom.from(room(member("前端", thread = "a"), member("后端", "codex", thread = "b"), member("评审")))!!
        val frontRows = listOf(row(item("fa", "u", "userMessage", asked("d1", "user", "前端", "@前端 @后端 开始"))), row(item("fa", "m", "agentMessage", "页面好了")),
            row(item("fb", "u", "userMessage", asked("d2", "后端", "前端", "「后端」 asks you:\n@前端 接一下"))), row(item("fb", "m", "agentMessage", "接好了")))
        val backRows = listOf(row(item("ba", "u", "userMessage", asked("d1", "user", "后端", "@前端 @后端 开始"))), row(item("ba", "m", "agentMessage", "接口好了")))
        val timelines = mapOf(own.key to NativeTimeline(turns = mapOf("fa" to NativeTurnInfo("fa", startedAtMs = 2_000), "fb" to NativeTurnInfo("fb")), activeTurn = "fb"),
            back.key to NativeTimeline(turns = mapOf("ba" to NativeTurnInfo("ba", startedAtMs = 2_500)), completedTurns = setOf("ba")))
        val blocks = TeamTranscript.blocks(team, "pc", timelines, mapOf(own.key to frontRows, back.key to backRows))
        assertEquals(listOf("前端" to "fa", "后端" to "ba", "前端" to "fb"), blocks.map { it.member.name to it.turn })
        assertEquals("the reader's words lead the first member they were for, and no other", listOf(true, false, false), blocks.map { it.leads })
        assertEquals(listOf(null, null, "后端"), blocks.map { it.askedBy })
        assertEquals("@前端 @后端 开始", blocks[0].ask?.text); assertEquals(frontRows[0], blocks[0].said)
        assertEquals("what was asked is not one of the member's rows", listOf(listOf("页面好了"), listOf("接口好了"), listOf("接好了")), blocks.map { block -> block.rows.map { it.items.first().text } })
        assertEquals("a turn only heard of is the newest, and at work", listOf(false, false, true), blocks.map { it.running })
        assertTrue(blocks.none { it.unanswered })
        // Stopped before it answered, a turn says so; one that answered before it was stopped has its answer to show.
        val stopped = TeamTranscript.blocks(team, "pc", mapOf(own.key to NativeTimeline(turns = mapOf("fa" to NativeTurnInfo("fa", status = "interrupted", startedAtMs = 5),
            "fb" to NativeTurnInfo("fb", status = "interrupted", startedAtMs = 6)), completedTurns = setOf("fa", "fb"))), mapOf(own.key to frontRows.take(3)))
        assertEquals(listOf("interrupted", "interrupted"), stopped.map { it.status })
        assertEquals(listOf(false, true), stopped.map { it.unanswered })

        // The lead's two turns began at 1s and 3s: the members' turns of 2s and 2.5s stand between them, the one at work after.
        val leadRows = listOf(row(item("l1", "u", "userMessage", "先看看")), row(item("l1", "m", "agentMessage", "看过了")), row(item("l2", "u", "userMessage", "然后呢")))
        val leadTimeline = NativeTimeline(turns = mapOf("l1" to NativeTurnInfo("l1", startedAtMs = 1_000), "l2" to NativeTurnInfo("l2", startedAtMs = 3_000)))
        val merged = TeamTranscript.merge(leadRows, leadTimeline, blocks)
        assertEquals(listOf(leadRows[0].key, leadRows[1].key, blocks[0].key, blocks[1].key, leadRows[2].key, blocks[2].key), merged.map { it.key })
        assertEquals(merged.size, merged.map { it.key }.toSet().size)
        assertEquals(leadRows.map { it.key }, TeamTranscript.merge(leadRows, leadTimeline, emptyList()).map { it.key })
        // A turn begun directly in a member's own conversation is the member's too, with its words as they were written.
        val alone = TeamTranscript.blocks(team, "pc", mapOf(own.key to NativeTimeline()), mapOf(own.key to listOf(row(item("fx", "u", "userMessage", "单独说一句")))))
        assertEquals(listOf(null), alone.map { it.ask }); assertEquals(1, alone.single().rows.size); assertNull(alone.single().said)

        // What was just said to members is shown until one of their turns tells of it.
        val sent = TeamOutgoing("o1", lead.key, "@前端 @后端 开始", 1_900, listOf("前端", "后端"), dispatch = "d1")
        val waiting = TeamOutgoing("o2", lead.key, "@评审 看一下", 9_000, listOf("评审"))
        assertEquals(listOf(waiting), TeamTranscript.unsent(listOf(sent, waiting), lead.key, blocks))
        assertEquals("known by its words until the computer has answered", emptyList<TeamOutgoing>(), TeamTranscript.unsent(listOf(sent.copy(dispatch = null)), lead.key, blocks))
        assertEquals(emptyList<TeamOutgoing>(), TeamTranscript.unsent(listOf(waiting), own.key, blocks))
    }

    @Test fun whatPocketPutAheadOfAMembersTurnSaysWhomItIsForAndTheMembersAreOfferedAfterAnAt() {
        val (context, words) = PocketContext.split(asked("d9", "lead", "前端", "The lead (Codex) asks you:\n@前端 改按钮"))!!
        assertTrue(context.team && !context.handoff && !context.task)
        assertEquals(listOf("d9", "lead", "前端"), listOf(context.dispatch, context.by, context.member))
        assertEquals(TeamAsk("d9", "lead", "前端", words), TeamAsk.of(context, words)); assertFalse(TeamAsk.of(context, words)!!.byReader)
        // What the lead is told ahead of a message names no member: it is no member's turn.
        assertNull(TeamAsk.of(PocketContext.split("<pocket-context kind=\"team\" by=\"user\" member=\"\">\nteam\n</pocket-context>\n\n好")!!.first, "好"))
        assertNull(TeamAsk.of(PocketContext("handoff", "Codex", "codex", "t", "b"), "x"))

        val team = TeamRoom.from(room(member("前端", thread = "a"), member("后端", "codex")))!!
        fun offered(text: String): List<ComposerSuggestion> {
            val trigger = composerTrigger(text, text.length)!!
            return composerSuggestionGroups(trigger, ComposerSuggestionsState(trigger = trigger, online = true, members = team.members)).flatMap { it.candidates }
        }
        assertEquals(listOf("@前端", "@后端"), offered("@").map { it.title })
        assertEquals(listOf("@后端"), offered("先 @后").map { it.title })
        val front = offered("@前").single()
        assertEquals(listOf("member:前端", "@前端", "claude", ComposerSuggestionGroup.Members), listOf(front.key, front.token, front.agent, front.group))
        assertEquals("Claude Code · web/ only", front.detail); assertNull(front.action); assertNull(front.reference)
        assertTrue(composerSuggestionGroups(composerTrigger("@", 1)!!, ComposerSuggestionsState(trigger = composerTrigger("@", 1), online = true)).none { it.group == ComposerSuggestionGroup.Members })
    }
}
