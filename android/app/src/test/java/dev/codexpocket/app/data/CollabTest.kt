package dev.codexpocket.app.data

import dev.codexpocket.app.ui.homeSafePreview
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

/**
 * Conversations that work together, as the phone reads them: a link as the computer keeps it, what Pocket put ahead
 * of the message that begins the far end, and what another agent takes after a slash.
 */
class CollabTest {
    private val codex = RuntimeInfo("codex-rt", "cli", "0.172.0", "store", true, setOf("c"), setOf("thread/read", "turn/start"))
    private val claude = RuntimeInfo("claude-rt", "cli", "unknown", "claude-store", true, setOf("a"), setOf("thread/read", "turn/start"),
        role = "agentHost", agent = "claude", agentName = "Claude Code")
    private val ours = ChatEntity(ThreadKey("pc", "store", "c"), "codex-rt", "cli", "Codex 的对话", "", "D:/work", 0, "idle", false)
    private val theirs = ChatEntity(ThreadKey("pc", "claude-store", "a"), "claude-rt", "cli", "Claude 的对话", "", "D:/work", 0, "idle", false, agent = "claude")
    private fun link(id: String, kind: String = "handoff", status: String = "running", to: String = "a", at: Long = 1) = buildJsonObject {
        put("id", id); put("kind", kind); put("by", "user"); put("note", "把测试补完"); put("status", status); put("turn", "t1"); put("createdAt", at); put("updatedAt", at)
        putJsonObject("from") { put("store", "store"); put("thread", "c"); put("agent", "codex"); put("name", "Codex"); put("title", "修复登录页") }
        putJsonObject("to") { put("store", "claude-store"); put("thread", to); put("agent", "claude"); put("name", "Claude Code"); put("title", "修复登录页") }
    }
    private fun state(chat: ChatEntity?, links: List<CollabLink> = emptyList()) = PocketState(initialized = true, paired = true, online = true, computerId = "pc",
        runtimes = listOf(codex, claude), capabilities = setOf(AgentsCapability, CollabCapability), chats = listOf(ours, theirs), selected = chat, collab = links,
        agents = listOf(AgentInfo("claude", "Claude Code", installed = true, online = true, runtimeId = "claude-rt", configStoreId = "claude-store"),
            AgentInfo("gemini", "Gemini CLI", installed = true, online = false), AgentInfo("goose", "Goose", installed = false, online = false)))

    @Test fun aLinkIsReadAsTheComputerKeepsItAndBelongsToBothItsEnds() {
        val read = CollabLink.from(link("l1"))!!
        assertEquals(CollabEnd("store", "c", "codex", "Codex", "修复登录页"), read.from)
        assertEquals(CollabEnd("claude-store", "a", "claude", "Claude Code", "修复登录页"), read.to)
        assertTrue(read.handoff && read.underWay && read.to.begun)
        assertEquals("t1", read.turn); assertNull(read.result); assertNull(read.error)
        assertTrue(read.from.isOf(ours) && read.to.isOf(theirs) && !read.to.isOf(ours))
        assertEquals(theirs.key, read.to.key("pc"))
        // A far end not yet begun is nobody's conversation; a kind this phone does not know is not a link.
        val starting = CollabLink.from(link("l2", status = "starting", to = ""))!!
        assertFalse(starting.to.begun); assertFalse(starting.to.isOf(theirs))
        assertNull(CollabLink.from(JsonObject(link("l3") + ("kind" to JsonPrimitive("merge")))))
        assertNull(CollabLink.from(JsonPrimitive("link")))
        val listed = CollabLink.list(buildJsonArray { add(link("l1")); add(link("l1")); add(link("l4", "delegate", "completed", at = 5)); add(JsonNull) })
        assertEquals(listOf("l1", "l4"), listed.map { it.id })
        assertFalse(listed[1].handoff || listed[1].underWay)

        val s = state(ours, listed)
        assertEquals("newest first", listOf("l4", "l1"), s.collabFor(ours).map { it.id })
        assertEquals(listOf("l4", "l1"), s.collabFor(theirs).map { it.id })
        assertTrue(s.collabFor(ours.copy(key = ours.key.copy(nativeId = "other"))).isEmpty())
        // A link told again takes the place of what was known of it; a new one is added.
        val done = read.copy(status = "completed", result = "测试补完了")
        assertEquals(listOf("completed", "completed"), listed.holding(done).map { it.status })
        assertEquals(3, listed.holding(starting).size)
    }

    @Test fun aConversationCanBeHandedOnOnlyWhereTheComputerLinksConversationsAndItIsReached() {
        assertTrue(state(ours).canCollaborate()); assertTrue(state(theirs).canCollaborate())
        assertFalse(state(ours).copy(capabilities = setOf(AgentsCapability)).canCollaborate())
        assertFalse("an older phone-side view of agents", state(ours).copy(capabilities = setOf(CollabCapability)).canCollaborate())
        assertFalse(state(ours).copy(online = false).canCollaborate())
        assertFalse(state(ours).copy(collabPending = true).canCollaborate())
        assertFalse(state(ours.copy(archived = true)).canCollaborate())
        assertFalse(state(ours).copy(runtimes = listOf(claude)).canCollaborate())
        // One of Codex's that is shown from what was saved can be handed on while a Codex runtime of its store runs.
        assertTrue(state(ours.copy(runtimeId = "history:store")).canCollaborate())
        assertFalse(state(ours.copy(runtimeId = "history:elsewhere")).canCollaborate())
        assertFalse(state(theirs.copy(runtimeId = "history:claude-store")).canCollaborate())
        assertFalse(state(null).canCollaborate())
        // Codex first, then every agent the computer can run; one that is not installed is not offered.
        assertEquals(listOf("codex" to "Codex", "claude" to "Claude Code", "gemini" to "Gemini CLI"), state(ours).collabAgents())
    }

    @Test fun whatPocketPutAheadOfAMessageIsWhereItComesFromAndNotWhatWasSaid() {
        val sent = "<pocket-context kind=\"handoff\" from=\"Codex\" agent=\"codex\" title=\"修复登录页\">\nThis conversation is handed over to you.\n\n# The first request\n修复提交按钮\n</pocket-context>\n\n把测试补完"
        val (context, rest) = PocketContext.split(sent)!!
        assertEquals(PocketContext("handoff", "Codex", "codex", "修复登录页", "This conversation is handed over to you.\n\n# The first request\n修复提交按钮"), context)
        assertEquals("把测试补完", rest)
        assertTrue(context.handoff && !context.task)
        val message = UserMessageParsing.parse(sent)
        assertEquals("把测试补完", message.request); assertEquals(context, message.context)
        // A task, with the files Codex's own wrapper names after it.
        val task = "<pocket-context kind=\"task\" from=\"Claude Code\" agent=\"claude\" title=\"发版\">\nThis task is given to you.\n</pocket-context>\n\n" +
            "# Files mentioned by the user:\n\n## a.png: C:\\a.png\nImage attachment: true\n## My request:\n看看这张图"
        val parsed = UserMessageParsing.parse(task)
        assertEquals("看看这张图", parsed.request); assertEquals(1, parsed.files.size); assertTrue(parsed.context!!.task)
        assertEquals("claude", parsed.context!!.agent)
        // Anything else is a message like any other.
        assertNull(PocketContext.split("把测试补完")); assertNull(UserMessageParsing.parse("把测试补完").context)
        assertNull("never closed", PocketContext.split("<pocket-context kind=\"handoff\">\nold"))
        assertEquals("plain", PocketContext.strip("plain"))
        // The list shows what was asked; a preview cut off inside what was carried over says nothing.
        assertEquals("把测试补完", homeSafePreview(sent))
        assertEquals("", homeSafePreview(sent.take(80)))
    }

    @Test fun anAgentsOwnCommandsAreOfferedAfterASlashBesideWhatPocketDoesItself() {
        val listed = AgentCommand.list(buildJsonArray {
            addJsonObject { put("name", "compact"); put("description", "Clear history but keep a summary"); put("hint", "[instructions]") }
            addJsonObject { put("name", "/review"); put("description", "Review a pull request") }
            addJsonObject { put("name", "mcp:github.search"); put("description", "") }
            addJsonObject { put("name", "two words") }
            addJsonObject { put("name", "review"); put("description", "again") }
            add(JsonPrimitive("init"))
        })
        assertEquals(listOf(AgentCommand("compact", "Clear history but keep a summary", "[instructions]"), AgentCommand("review", "Review a pull request"),
            AgentCommand("mcp:github.search")), listed)
        assertEquals(emptyList<AgentCommand>(), AgentCommand.list(null))
        val held = emptyMap<ThreadKey, List<AgentCommand>>().holding(theirs, listed)
        assertEquals(listed, state(theirs).copy(agentCommands = held).agentCommandsFor())
        assertTrue("Codex's conversations have none", held.holding(ours, listed) == held && state(ours).copy(agentCommands = held).agentCommandsFor().isEmpty())
        assertTrue(held.holding(theirs, emptyList()).isEmpty())

        fun offered(text: String, actions: Set<ComposerAction> = emptySet()): List<ComposerSuggestion> {
            val trigger = composerTrigger(text, text.length)!!
            val state = ComposerSuggestionsState(trigger = trigger, online = true, actions = actions, codex = false, commands = listed)
            return composerSuggestionGroups(trigger, state).flatMap { it.candidates }
        }
        assertEquals(listOf("/compact", "/review", "/mcp:github.search"), offered("/").map { it.title })
        assertEquals("Clear history but keep a summary · [instructions]", offered("/").first().detail)
        assertEquals("the words go into the message; nothing is run", listOf("/review" to null), offered("/rev").map { it.token to it.action })
        assertEquals(listOf("/mcp:github.search"), offered("/mcp:git").map { it.title })
        assertEquals("found by what it does as well", listOf("/review"), offered("/pull").map { it.title })
        // Named for it first, then holding it in the name, then only found by what it does.
        assertEquals(listOf("/mcp:github.search", "/compact", "/review"), offered("/s").map { it.title })
        assertEquals(listOf("/review", "/mcp:github.search", "/compact"), offered("/r").map { it.title })
        assertTrue("under the agent's own heading", offered("/").all { it.group == ComposerSuggestionGroup.Agent })
        // What Pocket does itself under the same name is offered once, as Pocket's.
        val both = offered("/comp", setOf(ComposerAction.Compact))
        assertEquals(listOf(ComposerAction.Compact), both.map { it.action })
        assertTrue(ComposerSuggestionsState(online = true).commands.isEmpty())
        assertNull("only at the start of the message", composerTrigger("see /review", 11))
    }

    @Test fun whatWasFoundInAnotherAgentsConversationSaysWhoseItIs() {
        val reply = buildJsonObject { putJsonArray("data") {
            addJsonObject { put("id", "a"); put("configStoreId", "claude-store"); put("runtimeId", "history:claude-store"); put("source", "cli"); put("agent", "claude")
                put("name", "发版说明"); putJsonArray("hits") { addJsonObject { put("role", "user"); put("snippet", "写发版说明"); put("start", 1); put("end", 3) } } }
            addJsonObject { put("id", "c"); put("configStoreId", "store"); put("runtimeId", "codex-rt")
                putJsonArray("hits") { addJsonObject { put("role", "assistant"); put("snippet", "发版完成"); put("start", 0); put("end", 2) } } }
        } }
        val matches = contentMatches(reply, "pc")
        assertEquals(listOf("claude", CodexAgent), matches.map { it.agent })
        assertEquals(theirs.key, matches[0].key)
    }
}
