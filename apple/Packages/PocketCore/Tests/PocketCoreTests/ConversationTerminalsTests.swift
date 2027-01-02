import XCTest
@testable import PocketCore

/// What a conversation left running: read from Codex's own list where there is one, otherwise from the conversation's rows.
final class ConversationTerminalsTests: XCTestCase {
    private let chat = ThreadKey(computer: "computer", store: "store", thread: "thread")

    private func command(_ turn: String, _ id: String, _ process: String?, status: String = "inProgress", output: String = "",
                         complete: Bool = false, text: String = "npm run dev") -> TimelineItem {
        var raw: JSON = ["id": .string(id), "type": "commandExecution",
                         "command": .string("\"C:\\\\Program Files\\\\PowerShell\\\\7\\\\pwsh.exe\" -Command '\(text)'"),
                         "cwd": .string("D:\\work\\shop"), "status": .string(status)]
        if let process { raw["processId"] = .string(process) }
        if !output.isEmpty { raw["aggregatedOutput"] = .string(output) }
        if complete { raw["exitCode"] = 0 }
        return TimelineItem(turnID: turn, raw: raw, complete: complete)
    }

    private func timeline(_ items: [TimelineItem], active: String? = nil) -> Timeline {
        var result = Timeline()
        result.items = items
        result.activeTurn = active
        result.completedTurns = Set(items.map(\.turnID).filter { $0 != active })
        return result
    }

    private func listed(_ process: String, _ item: String, cpu: Double? = 1.5, rss: Int64? = 81_234) -> RunningTerminal {
        var row: JSON = ["processId": .string(process), "itemId": .string(item), "command": "npm run dev", "cwd": "D:\\work\\shop", "osPid": 4242]
        if let cpu { row["cpuPercent"] = .number(cpu) }
        if let rss { row["rssKb"] = .integer(rss) }
        return ConversationTerminals.parse(row)!
    }

    func testARowOfCodexsListIsTakenWithItsOwnNamesAndNothingElse() {
        let terminal = listed("7", "call_1")
        XCTAssertEqual(terminal, RunningTerminal(processId: "7", itemId: "call_1", command: "npm run dev", cwd: "D:\\work\\shop",
                                                 cpuPercent: 1.5, rssKb: 81_234, listed: true))
        XCTAssertNil(ConversationTerminals.parse(["itemId": "call_1"]))
        XCTAssertNil(ConversationTerminals.parse(["processId": "7"]))
        XCTAssertNil(ConversationTerminals.parse(["processId": .string(String(repeating: "x", count: 65)), "itemId": "call_1"]))
        // Numbers that are not numbers are left out, never shown as zero.
        let odd = ConversationTerminals.parse(["processId": "7", "itemId": "i", "cpuPercent": "NaN", "rssKb": -3])!
        XCTAssertNil(odd.cpuPercent)
        XCTAssertNil(odd.rssKb)
    }

    func testATerminalTheReaderStoppedIsNotACommandThatFailed() {
        let killed = TimelineItem(turnID: "t1", raw: ["id": "server", "type": "commandExecution", "command": "node server.js",
                                                       "status": "failed", "processId": "3", "exitCode": -1], complete: true)
        let broken = TimelineItem(turnID: "t1", raw: ["id": "build", "type": "commandExecution", "command": "npm run build",
                                                      "status": "failed", "exitCode": 1], complete: true)
        let running = command("t1", "watch", "4")
        let before = timeline([killed, broken, running])
        // Nothing to mark: the conversation is left as it is.
        XCTAssertEqual(ConversationTerminals.markStopped(before, []).items, before.items)
        XCTAssertEqual(ConversationTerminals.markStopped(before, ["another"]).items, before.items)
        let after = ConversationTerminals.markStopped(before, ["server", "watch"])
        let stopped = after.items.first { $0.itemID == "server" }!
        XCTAssertTrue(ConversationTerminals.stoppedByReader(stopped))
        // Its exit code and everything else Codex said stay as they were.
        var stripped = stopped.raw
        stripped[ConversationTerminals.stopped] = .null
        let expected = killed.raw.object.filter { $0.key != ConversationTerminals.stopped }
        XCTAssertEqual(stripped.object.filter { $0.key != ConversationTerminals.stopped }, expected)
        // A real failure beside it is still a failure, and one being stopped is running until it has ended.
        let brokenAfter = after.items.first { $0.itemID == "build" }!
        XCTAssertFalse(ConversationTerminals.stoppedByReader(brokenAfter))
        let runningAfter = after.items.first { $0.itemID == "watch" }!
        XCTAssertTrue(ConversationTerminals.stoppedByReader(runningAfter))
        XCTAssertFalse(runningAfter.complete)
        // Marking twice changes nothing more.
        XCTAssertEqual(ConversationTerminals.markStopped(after, ["server", "watch"]).items, after.items)
    }

    func testWithoutAListOnlyCommandsLeftRunningAfterTheirTurnAreCalledTerminals() {
        let left = command("t1", "server", "3")
        let finished = command("t1", "build", "4", status: "completed", complete: true)
        let plain = command("t1", "once", nil)
        let current = command("t2", "tests", "5")
        let rows = timeline([left, finished, plain, current], active: "t2")
        let state = TerminalsState(chat: chat, supported: false)
        let shown = ConversationTerminals.shown(state, rows, chat, 0)
        XCTAssertEqual(shown.map(\.processId), ["3"])
        XCTAssertFalse(shown[0].listed)
        // Another conversation's state is never this one's.
        let other = TerminalsState(chat: ThreadKey(computer: "computer", store: "store", thread: "other"), listed: [listed("9", "x")], supported: true)
        XCTAssertEqual(ConversationTerminals.shown(other, rows, chat, 0).map(\.processId), ["3"])
        XCTAssertTrue(ConversationTerminals.shown(state, rows, nil, 0).isEmpty)
    }

    func testCodexsListWinsAndACommandOfTheTurnWaitsBeforeItIsAnnounced() {
        let rows = timeline([command("t1", "server", "3"), command("t2", "tests", "5")], active: "t2")
        let state = TerminalsState(chat: chat, listed: [listed("3", "server"), listed("5", "tests")], supported: true, readAt: 10_000,
                                   seenAt: ["3": 10_000, "5": 10_000])
        // Just seen: the one from an earlier turn is a terminal already, the one of this turn may be over in a moment.
        XCTAssertEqual(ConversationTerminals.shown(state, rows, chat, 10_000).map(\.processId), ["3"])
        XCTAssertEqual(ConversationTerminals.shown(state, rows, chat, 10_000 + ConversationTerminals.settleMillis).map(\.processId), ["3", "5"])
        // A row the conversation shows as running but Codex no longer lists has ended.
        var emptied = state
        emptied.listed = []
        XCTAssertTrue(ConversationTerminals.shown(emptied, rows, chat, 99_000).isEmpty)
        // A terminal whose row has not been read yet (an older page) is still a terminal.
        var unread = state
        unread.listed = [listed("8", "unread")]
        XCTAssertEqual(ConversationTerminals.shown(unread, rows, chat, 10_000).map(\.processId), ["8"])
    }

    func testTheCommandIsShownAsAReaderKnowsItAndTheOutputAsItsLastLines() {
        let output = (1...200).map { "line \($0)" }.joined(separator: "\n") + "\n\u{1B}[32m  ➜  Local:\u{1B}[0m   http://localhost:5173/\r\n" +
            "progress 10%\rprogress 80%\rready in 412 ms\n"
        let item = command("t1", "server", "3", output: output)
        let terminal = listed("3", "server")
        let rows = timeline([item])
        XCTAssertEqual(ConversationTerminals.display(rows, terminal), "npm run dev")
        let tail = ConversationTerminals.tail(rows, terminal)
        XCTAssertEqual(ConversationTerminals.tailLines, tail.components(separatedBy: "\n").count)
        XCTAssertTrue(tail.hasSuffix("ready in 412 ms"))
        XCTAssertTrue(tail.contains("  ➜  Local:   http://localhost:5173/"))
        XCTAssertFalse(tail.contains("progress 10%"))
        XCTAssertFalse(tail.contains("\u{1B}"))
        // Live output arrives appended to the row's text; it is the same tail.
        var live = item
        live.raw["aggregatedOutput"] = .string(output + "hmr update /src/App.tsx\n")
        XCTAssertTrue(ConversationTerminals.tail(timeline([live]), terminal).hasSuffix("hmr update /src/App.tsx"))
        XCTAssertEqual(ConversationTerminals.tail(timeline([]), terminal), "")
    }

    func testPortsNamedOnThisComputerAreFoundAndNothingElseIs() {
        let text = "Local: http://localhost:5173/\nNetwork: http://192.168.1.8:5173/\napi on 127.0.0.1:8787 and http://[::1]:3000\n" +
            "see https://example.com:8443/docs, pid 12345, 0.0.0.0:4321, localhost:5173 again, localhost:99999"
        XCTAssertEqual(ConversationTerminals.ports(text), [8787, 3000, 4321, 5173])
        XCTAssertTrue(ConversationTerminals.ports("listening on port 3000").isEmpty)
    }

    func testAServerThatPrintsNoAddressIsKnownByItsCommandLineAndByWhatItSaysItListensOn() {
        let requests = "127.0.0.1 - - [09/Dec/2026 17:13:57] \"GET /assets/media/tour.mp4 HTTP/1.1\" 200 -"
        XCTAssertEqual(ConversationTerminals.served("python -m http.server 4173 --bind 127.0.0.1", requests), [4173])
        XCTAssertEqual(ConversationTerminals.served("python -m http.server --bind 127.0.0.1 4173", ""), [4173])
        XCTAssertEqual(ConversationTerminals.served("python3 -m http.server", ""), [8000])
        XCTAssertEqual(ConversationTerminals.served("python -m http.server", "Serving HTTP on :: port 8000 (http://[::]:8000/) ..."), [8000])
        XCTAssertEqual(ConversationTerminals.served("node server.js", "Example app listening on port 3000"), [3000])
        XCTAssertEqual(ConversationTerminals.served("npx vite --port 5174", ""), [5174])
        XCTAssertEqual(ConversationTerminals.served("PORT=8080 npm start", ""), [8080])
        XCTAssertEqual(ConversationTerminals.served("npx serve -l 4321 dist", ""), [4321])
        // What it printed comes before what it was asked for, the latest address first.
        XCTAssertEqual(ConversationTerminals.served("npm run dev -- --port 5173", "Port 5173 is in use\n  Local: http://localhost:5174/"), [5174, 5173])
        XCTAssertEqual(ConversationTerminals.served("next dev", "- Local: http://localhost:3000\n- Local: http://localhost:3001"), [3001, 3000])
        // A number that is not a port a server listens on is not offered.
        for command in ["mkdir -p 2026", "ssh -p 22 host", "git log -p 10000 --", "head -l 20 file", "npm test", "curl --port-range 8000"] {
            XCTAssertEqual(ConversationTerminals.served(command, ""), [], command)
        }
    }

    func testPreviewPortsNeverComeFromPartOfAHostAnotherUrlsPathOrAnIncompleteNumber() {
        let notLocal = [
            "http://notlocalhost:3000/", "https://localhost:100000/", "http://dev.localhost:4000/",
            "http://example.test/localhost:4001", "https://example.test?return=localhost:4002",
            "http://localhost:5050@another.test/", "http://localhost:6000suffix",
            "http://localhost:5051.example", "http://127.0.0.10:8787/", "http://127.0.0.1:0/",
            "proxy:localhost:4400", "ftp://localhost:4005/",
        ]
        for value in notLocal { XCTAssertEqual(ConversationTerminals.ports(value), [], value) }
        XCTAssertEqual(ConversationTerminals.ports("Local: localhost:1, (https://[::]:65535/), 0.0.0.0：8。"), [1, 65535, 8])
    }

    func testTheListIsReadAgainAfterWhatCouldChangeItAndOtherwiseOnlyNowAndThen() {
        func event(_ method: String, _ type: String = "commandExecution") -> JSON {
            ["method": .string(method), "params": ["item": ["type": .string(type)]]]
        }
        XCTAssertTrue(ConversationTerminals.touches(event("item/started")))
        XCTAssertTrue(ConversationTerminals.touches(event("item/completed")))
        XCTAssertTrue(ConversationTerminals.touches(event("turn/completed")))
        XCTAssertFalse(ConversationTerminals.touches(event("item/started", "agentMessage")))
        XCTAssertFalse(ConversationTerminals.touches(event("item/commandExecution/outputDelta")))
        XCTAssertFalse(ConversationTerminals.touches(event("item/agentMessage/delta")))
        let empty = TerminalsState(chat: chat, supported: true, readAt: 1_000)
        XCTAssertTrue(ConversationTerminals.due(TerminalsState(), chat, dirty: false, now: 0))
        XCTAssertTrue(ConversationTerminals.due(empty, chat, dirty: true, now: 1_001))
        XCTAssertFalse(ConversationTerminals.due(empty, chat, dirty: false, now: 1_000 + ConversationTerminals.idleMillis - 1))
        XCTAssertTrue(ConversationTerminals.due(empty, chat, dirty: false, now: 1_000 + ConversationTerminals.idleMillis))
        var busy = empty
        busy.listed = [listed("3", "server")]
        XCTAssertFalse(ConversationTerminals.due(busy, chat, dirty: false, now: 1_000 + ConversationTerminals.busyMillis - 1))
        XCTAssertTrue(ConversationTerminals.due(busy, chat, dirty: false, now: 1_000 + ConversationTerminals.busyMillis))
        var watched = busy
        watched.watched = true
        XCTAssertTrue(ConversationTerminals.due(watched, chat, dirty: false, now: 1_000 + ConversationTerminals.watchedMillis))
        XCTAssertTrue(ConversationTerminals.due(busy, ThreadKey(computer: "computer", store: "store", thread: "other"), dirty: false, now: 1_001))
    }

    func testMemoryIsSaidInTheUnitThatFits() {
        XCTAssertEqual(ConversationTerminals.memory(512), "512 KB")
        XCTAssertEqual(ConversationTerminals.memory(81_234), "79 MB")
        XCTAssertEqual(ConversationTerminals.memory(2_621_440), "2.5 GB")
    }

    func testStoppedRowPreferenceKeepsItsChatAndReadsOldValues() {
        let row = StoppedTerminalRow(chat: chat, itemId: "server")
        XCTAssertEqual(StoppedTerminalRow.fromPreference(row.preference()), row)
        XCTAssertEqual(StoppedTerminalRow.fromPreference("server"), StoppedTerminalRow(chat: nil, itemId: "server"))
        XCTAssertEqual(StoppedTerminalRow.fromPreference("not-json"), StoppedTerminalRow(chat: nil, itemId: "not-json"))
    }
}
