package dev.codexpocket.app.ui

import dev.codexpocket.app.data.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class HomeStateTest {
    private fun chat(id: String, cwd: String = "D:/Work/Pocket", computer: String = "pc", runtime: String = "desktop", updated: Long = 10) =
        ChatEntity(ThreadKey(computer, "store", id), runtime, "desktop", "Native $id", "A useful summary", cwd, updated, "completed", false)

    @Test fun allProjectsGroupByComputerAndExactDirectoryWithStableOrdering() {
        val first = chat("a")
        val second = chat("b", cwd = "D:/Other/Pocket")
        val otherComputer = chat("c", computer = "pc-2")
        val olderDuplicate = first.copy(updatedAt = 1, title = "stale")
        val rows = listOf(otherComputer, second, olderDuplicate, first)
        val groups = homeProjectGroups(rows)
        assertEquals(3, groups.size)
        assertEquals(3, groups.map { it.id }.distinct().size)
        assertEquals(groups, homeProjectGroups(rows.reversed()))
        assertEquals("Native a", groups.flatMap { it.chats }.single { it.key == first.key }.title)
        assertEquals(3, groups.sumOf { it.chats.size })
    }

    @Test fun selectedProjectPartitionsRunningPinnedRecentWithoutDuplicates() {
        val running = chat("running").copy(pinned = true)
        val pin = chat("pin").copy(pinned = true)
        val recent = chat("recent")
        val rows = listOf(recent, running, pin, running)
        val groups = homeChatGroups(rows, mapOf(running.key.encoded to "inProgress"), "", false)
        assertEquals(listOf("running", "pinned", "recent"), groups.map { it.id })
        assertEquals(listOf(running), groups[0].chats)
        assertEquals(listOf(pin), groups[1].chats)
        assertEquals(listOf(recent), groups[2].chats)
        assertEquals(listOf("search"), homeChatGroups(rows, emptyMap(), "query", false).map { it.id })
        assertEquals(listOf("archive"), homeChatGroups(rows, emptyMap(), "query", true).map { it.id })
    }

    @Test fun overviewTakesWaitingRunningAndPinnedOutOfTheirProjectsAndShowsEachProjectsNewestFew() {
        val now = 1_800_000_000_000L
        val rows = (1..9).map { chat("a$it", updated = now - it * 1000L) }
        val waiting = rows[6]; val running = rows[7]; val pinned = rows[8].copy(pinned = true)
        val all = rows.take(6) + waiting + running + pinned
        val groups = homeOverviewGroups(all, mapOf(waiting.key.encoded to "pending", running.key.encoded to "inProgress"), now)
        assertEquals(listOf("attention", "running", "pinned"), groups.take(3).map { it.id })
        assertEquals(listOf(listOf(waiting), listOf(running), listOf(pinned)), groups.take(3).map { it.chats })
        val project = groups[3]
        assertEquals(rows.take(6), project.chats)
        assertEquals(HomeOverviewInitial, project.initial)
        assertEquals("Every conversation is on the page once", all.size, groups.sumOf { it.chats.size })
        // What is shown: its newest few, then what was asked for, never more than there is; closed sections keep their count.
        assertEquals(3, homeGroupShown(project, null))
        assertEquals(6, homeGroupShown(project, 13))
        assertEquals(3, homeGroupShown(project, 1))
        assertEquals("A section with no limit shows everything", 1, homeGroupShown(groups[0], null))
        assertEquals(2, homeGroupShown(project.copy(chats = rows.take(2)), null))
    }

    @Test fun projectsNothingHappenedInStartClosedButTheNewestFewAndTheFreshOnesStayOpen() {
        val day = 86_400_000L; val now = 1_800_000_000_000L
        // Eight projects worked in today, then four left for months.
        val fresh = (1..8).map { chat("f$it", cwd = "D:/Fresh$it", updated = now - it * 1000L) }
        val old = (1..4).map { chat("o$it", cwd = "D:/Old$it", updated = now - (60 + it) * day) }
        val groups = homeOverviewGroups(fresh + old, emptyMap(), now)
        assertEquals(12, groups.size)
        assertEquals("No more than six start open, however many are fresh", List(6) { false } + List(6) { true }, groups.map { it.folded })
        assertEquals(now - 1000L, groups.first().latest)
        // With nothing fresh at all, the newest three are still open: the page is never only headers.
        val stale = homeOverviewGroups(old, emptyMap(), now)
        assertEquals(listOf(false, false, false, true), stale.map { it.folded })
    }

    @Test fun aSectionKeepsWhatWasChosenForItByHandAndForgetsAChoiceThatIsHowItStarts() {
        val open = HomeChatGroup("p", "P", listOf(chat("a")))
        val closed = open.copy(id = "q", folded = true)
        assertTrue(homeGroupOpen(open, emptyList())); assertFalse(homeGroupOpen(closed, emptyList()))
        val one = homeGroupToggled(open, emptyList())
        assertEquals(listOf("c:p"), one); assertFalse(homeGroupOpen(open, one))
        assertEquals("Opened again it is as it starts: nothing is kept", emptyList<String>(), homeGroupToggled(open, one))
        val two = homeGroupToggled(closed, one)
        assertEquals(listOf("c:p", "o:q"), two); assertTrue(homeGroupOpen(closed, two))
        // A project that has since become fresh keeps the hand's choice rather than flipping.
        assertTrue(homeGroupOpen(closed.copy(folded = false), two))
        assertEquals(listOf("c:p"), homeGroupToggled(closed, two))
    }

    @Test fun oneProjectsOwnPageShowsMoreOfItAtOnce() {
        val rows = (1..30).map { chat("r$it", updated = 1000L - it) }
        val recent = homeChatGroups(rows, emptyMap(), "", false).single()
        assertEquals("recent", recent.id)
        assertEquals(HomeProjectInitial, homeGroupShown(recent, null))
        assertEquals(HomeProjectStep, recent.step)
        // Search results and the archive are whole: there is nothing to ask for.
        assertEquals(30, homeGroupShown(homeChatGroups(rows, emptyMap(), "native", false).single(), null))
    }

    @Test fun filtersApplyComputerRuntimeProjectArchiveAndSafeSearchTogether() {
        val match = chat("a").copy(archived = true)
        val rows = listOf(match, chat("b", computer = "pc-2").copy(archived = true),
            chat("c", runtime = "cli").copy(archived = true), chat("d"),
            chat("e", cwd = "D:/Other/Pocket").copy(archived = true))
        assertEquals(listOf(match), homeFilteredChats(rows, "pc", "desktop", HomeProject("pc", match.cwd), "useful", true))
        assertTrue(homeFilteredChats(rows, "pc", "desktop", HomeProject("pc", match.cwd.lowercase()), "", true).isEmpty())
        val unsafe = match.copy(preview = "{\"method\":\"hook/started\",\"params\":{\"text\":\"secret-needle\"}}")
        assertTrue(homeFilteredChats(listOf(unsafe), "pc", null, null, "secret-needle", true).isEmpty())
    }

    @Test fun summariesNeverExposeProtocolHooksOrStructuredPayloads() {
        listOf("{\"method\":\"thread/updated\"}", "[ {\"type\":\"hookPrompt\"} ]",
            "<hook_context>internal</hook_context>", "hook/started secret", "item/completed {payload}", "SessionStart:resume internal context", "Hook started: internal",
            "```json\n{\"method\":\"item/started\"}\n```", "<send_user_message_question_reply>private</send_user_message_question_reply>")
            .forEach { assertEquals(it, "", homeSafePreview(it)) }
        assertEquals("Fix React hooks and add tests", homeSafePreview("Fix React hooks\n  and add tests"))
        assertTrue(homeSafePreview("a".repeat(400)).length <= 160)
        assertEquals("", homeSafePreview("  "))
    }

    @Test fun scopeKeysCannotBleedBetweenComputersRuntimesOrProjects() {
        val scopes = listOf(homeScopeKey("pc", null), homeScopeKey("pc", "cli"), homeScopeKey("pc-2", "cli"),
            homeScopeKey("a:b", "c"), homeScopeKey("a", "b:c"))
        assertEquals(scopes.size, scopes.distinct().size)
        assertNotEquals(HomeProject("pc", "D:/A").id, HomeProject("pc-2", "D:/A").id)
        assertNotEquals(HomeProject("pc", "D:/A").id, HomeProject("pc", "D:/a").id)
    }

    @Test fun submittedApprovalsAreNotPendingButUnansweredQuestionsAre() {
        val row = chat("a")
        val runtime = RuntimeInfo("desktop", "desktop", "1", "store", true, emptySet(), emptySet())
        val approval = PendingApproval("desktop", JsonPrimitive(1), "item/commandExecution/requestApproval", buildJsonObject { put("threadId", "a") }, submitted = true)
        val state = PocketState(online = true, computerId = "pc", runtimes = listOf(runtime), chats = listOf(row), approvals = listOf(approval))
        assertEquals("completed", homeChatStatus(state, row))
        val question = buildJsonObject { put("id", "q"); put("title", "Choose"); put("submitted", false) }
        val pending = state.copy(pendingQuestions = mapOf(row.key.encoded to listOf(question)))
        assertEquals("pending", homeChatStatus(pending, row))
        assertEquals("pending", homeChatStatus(pending.copy(online = false), row))
        assertEquals("failed", homeChatStatus(state.copy(online = false), row.copy(status = "failed")))
        assertEquals("offline", homeChatStatus(state.copy(online = false), row))
    }

    @Test fun secondsAndMillisecondsRepresentTheSameUpdateTime() {
        assertEquals(1_799_999_999_000L, homeUpdatedAtMillis(1_799_999_999L))
        assertEquals(1_799_999_999_000L, homeUpdatedAtMillis(1_799_999_999_000L))
        assertEquals(0L, homeUpdatedAtMillis(-1))
    }

    @Test fun runningMarkerSurvivesReconnectWithoutClaimingFreshExecution() {
        val row = chat("running").copy(status = "active")
        val offline = PocketState(computerId = "pc", chats = listOf(row))
        assertEquals("lastRunning", homeChatStatus(offline, row))
        assertEquals("lastRunning", homeChatStatus(offline.copy(online = true), row))
        val runtime = RuntimeInfo("desktop", "desktop", "1", "store", true, setOf("running"), emptySet())
        assertEquals("inProgress", homeChatStatus(offline.copy(online = true, runtimes = listOf(runtime)), row))
        assertEquals("offline", homeChatStatus(offline, row.copy(status = "completed")))
    }

    @Test fun projectChipsKeepRecentOrderAndRetainSelectionAcrossPartialRefreshes() {
        val old = chat("old", cwd = "D:/Old", updated = 1)
        val recent = chat("recent", cwd = "D:/Recent", updated = 20)
        val selected = HomeProject("pc", "D:/Selected")
        assertEquals(listOf(selected, HomeProject("pc", recent.cwd), HomeProject("pc", old.cwd)),
            homeProjects(listOf(old, recent, recent), "pc", null, selected))
        assertTrue(homeProjects(listOf(old, recent), "different-pc", null, null).isEmpty())
    }

    @Test fun oneFolderIsOneProjectWhicheverWayItsPathIsWritten() {
        // Codex writes a Windows folder as the system gives its full name; another agent keeps the spelling it was given.
        val codex = chat("codex", cwd = "\\\\?\\D:\\Work\\Shop", updated = 20)
        val claude = chat("claude", cwd = "D:/Work/Shop/", updated = 10)
        val other = chat("other", cwd = "D:/Work/shop", updated = 5)
        val rows = listOf(codex, claude, other)
        assertEquals(listOf(HomeProject("pc", codex.cwd), HomeProject("pc", other.cwd)), homeProjects(rows, "pc", null, null))
        assertEquals("the spelling first met is the one shown", "\\\\?\\D:\\Work\\Shop", homeProjects(rows, "pc", null, null).first().cwd)
        assertEquals(listOf(listOf(codex, claude), listOf(other)), homeProjectGroups(rows).map { it.chats })
        assertEquals(listOf(codex, claude), homeFilteredChats(rows, "pc", null, HomeProject("pc", claude.cwd), "", false))
        assertEquals(HomeProject("pc", "D:/Work/Shop").id, HomeProject("pc", "D:\\Work\\Shop").id)
        assertEquals(listOf("C:\\", "C:\\a", "/home/me/a/", "relative/a", "", "D:"), listOf("C:/", "C:/a/", "/home/me/a/", "relative/a", "", "D:").map(::homeFolder))
        assertEquals("D:\\Work\\Shop", homeFolder("\\\\?\\D:\\Work\\Shop\\"))
        // A share is written with the same prefix and is not a folder on a drive.
        assertEquals("\\\\?\\UNC\\server\\share", homeFolder("\\\\?\\UNC\\server\\share"))
        assertNotEquals("its case is its own", HomeProject("pc", "D:/Work/Shop"), HomeProject("pc", "D:/work/shop"))
    }

    @Test fun blankDirectoryIsOneRealProjectAndNeverAllProjects() {
        val unassigned = chat("blank", cwd = "")
        val other = chat("other")
        assertEquals(listOf(unassigned), homeFilteredChats(listOf(unassigned, other), "pc", null, HomeProject("pc", ""), "", false))
        assertEquals(2, homeProjectGroups(listOf(unassigned, other)).size)
    }
}
