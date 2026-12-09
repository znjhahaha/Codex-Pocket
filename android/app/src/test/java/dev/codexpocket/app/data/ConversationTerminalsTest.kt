package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

/** What a conversation left running: read from Codex's own list where there is one, otherwise from the conversation's rows. */
class ConversationTerminalsTest {
    private val chat = ThreadKey("computer", "store", "thread")
    private fun command(turn: String, id: String, process: String?, status: String = "inProgress", output: String = "", complete: Boolean = false,
        text: String = "npm run dev") = TimelineItem.from(turn, buildJsonObject {
        put("id", id); put("type", "commandExecution"); put("command", "\"C:\\\\Program Files\\\\PowerShell\\\\7\\\\pwsh.exe\" -Command '$text'")
        put("cwd", "D:\\work\\shop"); put("status", status); process?.let { put("processId", it) }
        if (output.isNotEmpty()) put("aggregatedOutput", output)
        if (complete) put("exitCode", 0)
    }, complete)
    private fun timeline(vararg items: TimelineItem, active: String? = null) = NativeTimeline(items.associateBy { it.key }, activeTurn = active,
        completedTurns = items.map { it.turnId }.filter { it != active }.toSet())
    private fun listed(process: String, item: String, cpu: Double? = 1.5, rss: Long? = 81_234) = ConversationTerminals.parse(buildJsonObject {
        put("processId", process); put("itemId", item); put("command", "npm run dev"); put("cwd", "D:\\work\\shop")
        cpu?.let { put("cpuPercent", it) }; rss?.let { put("rssKb", it) }; put("osPid", 4242)
    })!!

    @Test fun aRowOfCodexsListIsTakenWithItsOwnNamesAndNothingElse() {
        val terminal = listed("7", "call_1")
        assertEquals(RunningTerminal("7", "call_1", "npm run dev", "D:\\work\\shop", 1.5, 81_234, listed = true), terminal)
        assertNull(ConversationTerminals.parse(buildJsonObject { put("itemId", "call_1") }))
        assertNull(ConversationTerminals.parse(buildJsonObject { put("processId", "7") }))
        assertNull(ConversationTerminals.parse(buildJsonObject { put("processId", "x".repeat(65)); put("itemId", "call_1") }))
        // Numbers that are not numbers are left out, never shown as zero.
        val odd = ConversationTerminals.parse(buildJsonObject { put("processId", "7"); put("itemId", "i"); put("cpuPercent", "NaN"); put("rssKb", -3) })!!
        assertNull(odd.cpuPercent); assertNull(odd.rssKb)
    }

    @Test fun aTerminalTheReaderStoppedIsNotACommandThatFailed() {
        val killed = TimelineItem.from("t1", buildJsonObject {
            put("id", "server"); put("type", "commandExecution"); put("command", "node server.js"); put("status", "failed"); put("processId", "3"); put("exitCode", -1)
        }, true)
        val broken = TimelineItem.from("t1", buildJsonObject {
            put("id", "build"); put("type", "commandExecution"); put("command", "npm run build"); put("status", "failed"); put("exitCode", 1)
        }, true)
        val running = command("t1", "watch", "4")
        val before = timeline(killed, broken, running)
        assertEquals(ActivityStatus.Failed, NativeActivityPresentation.state(killed))
        // Nothing to mark: the same conversation, not a copy.
        assertSame(before, ConversationTerminals.markStopped(before, emptySet()))
        assertSame(before, ConversationTerminals.markStopped(before, setOf("another")))
        val after = ConversationTerminals.markStopped(before, setOf("server", "watch"))
        val stopped = after.items.getValue(killed.key)
        assertTrue(ConversationTerminals.stoppedByReader(stopped))
        assertEquals(ActivityStatus.Interrupted, NativeActivityPresentation.state(stopped))
        // Its exit code and everything else Codex said stay as they were.
        assertEquals(killed.raw, JsonObject(stopped.raw - ConversationTerminals.STOPPED))
        // A real failure beside it is still a failure, and one being stopped is running until it has ended.
        assertEquals(ActivityStatus.Failed, NativeActivityPresentation.state(after.items.getValue(broken.key)))
        assertEquals(ActivityStatus.Running, NativeActivityPresentation.state(after.items.getValue(running.key)))
        // Marking twice changes nothing more.
        assertSame(after, ConversationTerminals.markStopped(after, setOf("server", "watch")))
    }

    @Test fun withoutAListOnlyCommandsLeftRunningAfterTheirTurnAreCalledTerminals() {
        val left = command("t1", "server", "3")
        val finished = command("t1", "build", "4", status = "completed", complete = true)
        val plain = command("t1", "once", null)
        val current = command("t2", "tests", "5")
        val timeline = timeline(left, finished, plain, current, active = "t2")
        val state = TerminalsState(chat, supported = false)
        assertEquals(listOf("3"), ConversationTerminals.shown(state, timeline, chat, 0).map { it.processId })
        assertFalse(ConversationTerminals.shown(state, timeline, chat, 0).single().listed)
        // Another conversation's state is never this one's.
        assertEquals(listOf("3"), ConversationTerminals.shown(TerminalsState(chat.copy(nativeId = "other"), listOf(listed("9", "x")), true), timeline, chat, 0).map { it.processId })
        assertTrue(ConversationTerminals.shown(state, timeline, null, 0).isEmpty())
    }

    @Test fun aHydratedBackgroundCommandLivesPastItsTurnAndStillReceivesOutput() {
        val server = command("t1", "server", "3", output = "before\n")
        val exited = command("t1", "done", "4", complete = true)
        val ordinary = command("t1", "ordinary", null)
        val snapshot = NativeReducer.snapshot(buildJsonObject {
            putJsonArray("turns") { addJsonObject {
                put("id", "t1"); put("status", "completed")
                put("items", JsonArray(listOf(server.raw, exited.raw, ordinary.raw)))
            } }
        })
        assertTrue("t1" in snapshot.completedTurns)
        assertFalse(snapshot.items.getValue(server.key).complete)
        assertTrue(snapshot.items.getValue(exited.key).complete)
        assertTrue(snapshot.items.getValue(ordinary.key).complete)
        val observed = ConversationTerminals.shown(TerminalsState(chat, supported = false), snapshot, chat, 0).single()
        assertEquals("3", observed.processId)
        val updated = NativeReducer.reduce(snapshot, buildJsonObject {
            put("method", "item/commandExecution/outputDelta")
            putJsonObject("params") { put("turnId", "t1"); put("itemId", "server"); put("delta", "after\n") }
        })
        assertEquals("before\nafter", ConversationTerminals.tail(updated, observed))
    }

    @Test fun codexsListWinsAndACommandOfTheTurnWaitsBeforeItIsAnnounced() {
        val timeline = timeline(command("t1", "server", "3"), command("t2", "tests", "5"), active = "t2")
        val state = TerminalsState(chat, listOf(listed("3", "server"), listed("5", "tests")), supported = true, readAt = 10_000,
            seenAt = mapOf("3" to 10_000, "5" to 10_000))
        // Just seen: the one from an earlier turn is a terminal already, the one of this turn may be over in a moment.
        assertEquals(listOf("3"), ConversationTerminals.shown(state, timeline, chat, 10_000).map { it.processId })
        assertEquals(listOf("3", "5"), ConversationTerminals.shown(state, timeline, chat, 10_000 + ConversationTerminals.SETTLE_MILLIS).map { it.processId })
        // A row the conversation shows as running but Codex no longer lists has ended.
        assertTrue(ConversationTerminals.shown(state.copy(listed = emptyList()), timeline, chat, 99_000).isEmpty())
        // A terminal whose row has not been read yet (an older page) is still a terminal.
        assertEquals(listOf("8"), ConversationTerminals.shown(state.copy(listed = listOf(listed("8", "unread"))), timeline, chat, 10_000).map { it.processId })
    }

    @Test fun theCommandIsShownAsAReaderKnowsItAndTheOutputAsItsLastLines() {
        val output = (1..200).joinToString("\n") { "line $it" } + "\n\u001B[32m  ➜  Local:\u001B[0m   http://localhost:5173/\r\n" +
            "progress 10%\rprogress 80%\rready in 412 ms\n"
        val item = command("t1", "server", "3", output = output)
        val terminal = listed("3", "server")
        val timeline = timeline(item)
        assertEquals("npm run dev", ConversationTerminals.display(timeline, terminal))
        val tail = ConversationTerminals.tail(timeline, terminal)
        assertEquals(ConversationTerminals.TAIL_LINES, tail.lines().size)
        assertTrue(tail.endsWith("ready in 412 ms"))
        assertTrue("  ➜  Local:   http://localhost:5173/" in tail)
        assertFalse("progress 10%" in tail); assertFalse('\u001B' in tail)
        // Live output arrives appended to the row's text; it is the same tail.
        val live = item.copy(text = item.text + "hmr update /src/App.tsx\n")
        assertTrue(ConversationTerminals.tail(timeline(live), terminal).endsWith("hmr update /src/App.tsx"))
        assertEquals("", ConversationTerminals.tail(timeline(), terminal))
    }

    @Test fun portsNamedOnThisComputerAreFoundAndNothingElseIs() {
        val text = "Local: http://localhost:5173/\nNetwork: http://192.168.1.8:5173/\napi on 127.0.0.1:8787 and http://[::1]:3000\n" +
            "see https://example.com:8443/docs, pid 12345, 0.0.0.0:4321, localhost:5173 again, localhost:99999"
        assertEquals(listOf(8787, 3000, 4321, 5173), ConversationTerminals.ports(text))
        assertTrue(ConversationTerminals.ports("listening on port 3000").isEmpty())
    }

    @Test fun aServerThatPrintsNoAddressIsKnownByItsCommandLineAndByWhatItSaysItListensOn() {
        val requests = "127.0.0.1 - - [09/Dec/2026 17:13:57] \"GET /assets/media/tour.mp4 HTTP/1.1\" 200 -"
        assertEquals(listOf(4173), ConversationTerminals.served("python -m http.server 4173 --bind 127.0.0.1", requests))
        assertEquals(listOf(4173), ConversationTerminals.served("python -m http.server --bind 127.0.0.1 4173", ""))
        assertEquals(listOf(8000), ConversationTerminals.served("python3 -m http.server", ""))
        assertEquals(listOf(8000), ConversationTerminals.served("python -m http.server", "Serving HTTP on :: port 8000 (http://[::]:8000/) ..."))
        assertEquals(listOf(3000), ConversationTerminals.served("node server.js", "Example app listening on port 3000"))
        assertEquals(listOf(5174), ConversationTerminals.served("npx vite --port 5174", ""))
        assertEquals(listOf(8080), ConversationTerminals.served("PORT=8080 npm start", ""))
        assertEquals(listOf(4321), ConversationTerminals.served("npx serve -l 4321 dist", ""))
        // What it printed comes before what it was asked for, the latest address first.
        assertEquals(listOf(5174, 5173), ConversationTerminals.served("npm run dev -- --port 5173", "Port 5173 is in use\n  Local: http://localhost:5174/"))
        assertEquals(listOf(3001, 3000), ConversationTerminals.served("next dev", "- Local: http://localhost:3000\n- Local: http://localhost:3001"))
        // A number that is not a port a server listens on is not offered.
        for (command in listOf("mkdir -p 2026", "ssh -p 22 host", "git log -p 10000 --", "head -l 20 file", "npm test", "curl --port-range 8000"))
            assertEquals(command, emptyList<Int>(), ConversationTerminals.served(command, ""))
    }

    @Test fun previewPortsNeverComeFromPartOfAHostAnotherUrlsPathOrAnIncompleteNumber() {
        val notLocal = listOf(
            "http://notlocalhost:3000/", "https://localhost:100000/", "http://dev.localhost:4000/",
            "http://example.test/localhost:4001", "https://example.test?return=localhost:4002",
            "http://localhost:5050@another.test/", "http://localhost:6000suffix",
            "http://localhost:5051.example", "http://127.0.0.10:8787/", "http://127.0.0.1:0/",
            "proxy:localhost:4400", "ftp://localhost:4005/",
        )
        notLocal.forEach { assertEquals(it, emptyList<Int>(), ConversationTerminals.ports(it)) }
        assertEquals(listOf(1, 65535, 8), ConversationTerminals.ports("Local: localhost:1, (https://[::]:65535/), 0.0.0.0：8。"))
    }

    @Test fun theListIsReadAgainAfterWhatCouldChangeItAndOtherwiseOnlyNowAndThen() {
        fun event(method: String, type: String = "commandExecution") = buildJsonObject { put("method", method)
            put("params", buildJsonObject { put("item", buildJsonObject { put("type", type) }) }) }
        assertTrue(ConversationTerminals.touches(event("item/started")))
        assertTrue(ConversationTerminals.touches(event("item/completed")))
        assertTrue(ConversationTerminals.touches(event("turn/completed")))
        assertFalse(ConversationTerminals.touches(event("item/started", "agentMessage")))
        assertFalse(ConversationTerminals.touches(event("item/commandExecution/outputDelta")))
        assertFalse(ConversationTerminals.touches(event("item/agentMessage/delta")))
        val empty = TerminalsState(chat, supported = true, readAt = 1_000)
        assertTrue(ConversationTerminals.due(TerminalsState(), chat, dirty = false, now = 0))
        assertTrue(ConversationTerminals.due(empty, chat, dirty = true, now = 1_001))
        assertFalse(ConversationTerminals.due(empty, chat, dirty = false, now = 1_000 + ConversationTerminals.IDLE_MILLIS - 1))
        assertTrue(ConversationTerminals.due(empty, chat, dirty = false, now = 1_000 + ConversationTerminals.IDLE_MILLIS))
        val busy = empty.copy(listed = listOf(listed("3", "server")))
        assertFalse(ConversationTerminals.due(busy, chat, dirty = false, now = 1_000 + ConversationTerminals.BUSY_MILLIS - 1))
        assertTrue(ConversationTerminals.due(busy, chat, dirty = false, now = 1_000 + ConversationTerminals.BUSY_MILLIS))
        assertTrue(ConversationTerminals.due(busy.copy(watched = true), chat, dirty = false, now = 1_000 + ConversationTerminals.WATCHED_MILLIS))
        assertTrue(ConversationTerminals.due(busy, chat.copy(nativeId = "other"), dirty = false, now = 1_001))
    }

    @Test fun memoryIsSaidInTheUnitThatFits() {
        assertEquals("512 KB", ConversationTerminals.memory(512))
        assertEquals("79 MB", ConversationTerminals.memory(81_234))
        assertEquals("2.5 GB", ConversationTerminals.memory(2_621_440))
    }
}
