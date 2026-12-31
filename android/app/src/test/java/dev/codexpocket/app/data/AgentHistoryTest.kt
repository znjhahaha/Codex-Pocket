package dev.codexpocket.app.data

import dev.codexpocket.app.ui.homeAgents
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

/** The sessions another agent keeps of its own, as the phone reads them from the computer and narrows them down to bring in. */
class AgentHistoryTest {
    private fun row(id: String, cwd: String? = "D:/work/shop", title: String = "修复登录页", at: Long? = 1_000, thread: String? = null, team: String? = null, member: String? = null) =
        buildJsonObject {
            put("sessionId", id); cwd?.let { put("cwd", it) }; put("title", title); if (at != null) put("updatedAt", at) else put("updatedAt", JsonNull)
            put("threadId", thread?.let(::JsonPrimitive) ?: JsonNull); team?.let { put("team", it) }; member?.let { put("member", it) }
        }
    private val now = 40L * 86_400
    private fun session(id: String, cwd: String, at: Long, thread: String? = null, title: String = id) = HistorySession(id, cwd, title, at, thread)

    @Test fun aPageIsReadWithWhereEachSessionStandsHereOnceEachAndWithTheNextCursor() {
        val page = HistoryPage.from("claude", buildJsonObject {
            put("agent", "claude"); put("configStoreId", "claude-store"); put("nextCursor", "offset:50")
            put("data", JsonArray(listOf(row("cli-1", title = "看一下\n\t日志"), row("here", thread = "t-9", team = "书架", member = "前端", at = null),
                row("cli-1"), row("", title = "无编号"), row("no-cwd", cwd = null), JsonPrimitive("x"))))
        })
        assertEquals("offset:50", page.next); assertEquals("claude-store", page.store)
        assertEquals(listOf(HistorySession("cli-1", "D:/work/shop", "看一下 日志", 1_000), HistorySession("here", "D:/work/shop", "修复登录页", 0, "t-9", "书架", "前端")), page.sessions)
        assertFalse(page.sessions[0].here); assertTrue(page.sessions[1].here)
        assertNull(HistoryPage.from("claude", buildJsonObject { put("data", JsonArray(emptyList())); put("nextCursor", JsonNull) }).next)
    }

    @Test fun aTitleIsSentBackOnOneLineAndNoneThatSaysNothing() {
        assertEquals("第一行 第二行 [0m", historyTitle(" 第一行\r\n\t第二行\u001b[0m "))
        assertEquals(1024, historyTitle("字".repeat(3000))!!.length)
        assertNull(historyTitle(" \n\t "))
    }

    @Test fun theSessionsAreNarrowedByProjectHowRecentAndWordsAndThoseHereAreLeftOutUnlessAskedFor() {
        val all = listOf(session("old", "D:/work/shop", now - 40 * 86_400), session("week", "d:\\work\\shop\\", now - 3 * 86_400),
            session("today", "D:/work/blog", now - 600, title = "今天的 Blog"), session("here", "D:/work/blog", now - 60, thread = "t1"))
        fun ids(cwd: String?, span: HistorySpan, query: String = "", here: Boolean = false) = historyShown(all, cwd, span, query, here, now).map { it.sessionId }
        assertEquals(listOf("week", "old"), ids("D:/work/shop", HistorySpan.All))
        assertEquals(listOf("today", "week"), ids(null, HistorySpan.Week))
        assertEquals(listOf("today"), ids(null, HistorySpan.Today))
        assertEquals(listOf("today"), ids(null, HistorySpan.All, "blog"))
        assertEquals(listOf("today", "week", "old"), ids(null, HistorySpan.All))
        assertEquals(listOf("here", "today", "week", "old"), ids(null, HistorySpan.All, here = true))
        // Each project once, however its folder is spelled: the most used first and, of as many, the one used last.
        assertEquals(listOf("D:/work/blog", "D:/work/shop"), historyProjects(all))
        assertEquals(listOf("D:/work/shop", "D:/work/blog"), historyProjects(all + session("more", "D:/work/shop", 1)))
    }

    @Test fun theListIsOfferedByAgentCodexFirstThenTheOthersByHowManyConversationsTheyHave() {
        fun chat(id: String, agent: String, computer: String = "pc") = ChatEntity(ThreadKey(computer, "s", id), "rt", "cli", id, "", "D:/w", 0, "idle", false, agent = agent)
        val chats = listOf(chat("a", "claude"), chat("b", "gemini"), chat("c", "claude"), chat("d", CodexAgent), chat("e", "qwen", computer = "other"))
        assertEquals(listOf(CodexAgent, "claude", "gemini"), homeAgents(chats, "pc"))
        assertEquals(listOf("claude"), homeAgents(listOf(chat("a", "claude")), "pc"))
    }
}
