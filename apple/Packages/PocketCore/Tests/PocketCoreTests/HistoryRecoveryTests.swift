import XCTest
@testable import PocketCore

actor ScriptedTransport: PocketTransport {
    enum Step: Sendable { case reply(JSON), rejection(String) }
    private var replies: [Step]
    private var recorded: [WireAction] = []
    private var mutationIDs: [String?] = []
    private var timeouts: [UInt32] = []
    init(_ replies: [JSON]) { self.replies = replies.map(Step.reply) }
    init(steps: [Step]) { self.replies = steps }
    func connect(config: JSON) async throws {}
    func disconnect() async {}
    func nextEvent() async throws -> JSON? { nil }
    func request(method: String, params: JSON, commandID: String?, timeout: UInt32) async throws -> JSON {
        recorded.append(WireAction(method, params))
        mutationIDs.append(commandID)
        timeouts.append(timeout)
        guard !replies.isEmpty else { throw PocketError.protocolFailure("unexpected_request") }
        switch replies.removeFirst() {
        case .reply(let value): return value
        case .rejection(let code): throw TestWireRejection(code: code)
        }
    }
    func requests() -> [WireAction] { recorded }
    func commandIDs() -> [String?] { mutationIDs }
    func requestTimeouts() -> [UInt32] { timeouts }
}
private struct TestWireRejection: WireRejection { let code: String }

final class HistoryRecoveryTests: XCTestCase {
    func testDesktopFollowerUsesPersistedReaderDespiteAdvertisingMetadataRead() async throws {
        let runtime = Runtime(["id": "desktop", "source": "desktop", "online": true, "capabilities": ["thread/read"]])
        let source = HistoryReader.preferredSource(runtime: runtime, persistedAvailable: true)
        XCTAssertEqual(source, .persisted)
        let transport = ScriptedTransport([["thread": ["id": "thread"], "data": [], "nextCursor": "disk-cursor"]])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "desktop", raw: [:])
        let page = try await HistoryReader.read(transport: transport, chat: chat, source: source)
        XCTAssertEqual(page.source, .persisted); XCTAssertEqual(page.next, "disk-cursor")
        let calls = await transport.requests(); XCTAssertEqual(calls.map(\.method), ["threads/history/read"])
    }
    func testNativeUnavailableFallsBackWithoutForwardingNativeCursor() async throws {
        for code in ["native_history_unavailable", "runtime_offline", "runtime_unavailable", "unsupported", "-32601"] {
            let transport = ScriptedTransport(steps: [.rejection(code), .reply(["thread": ["id": "thread"], "data": [turn("known", "text", status: "completed")], "nextCursor": "disk-next"])])
            let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
            let page = try await HistoryReader.read(transport: transport, chat: chat, source: .native, cursor: "native-older", knownTurns: ["known"], nativePaging: true, persistedFallback: true)
            XCTAssertEqual(page.source, .persisted); XCTAssertEqual(page.next, "disk-next")
            let calls = await transport.requests()
            XCTAssertEqual(calls[0].params["params"]["cursor"], "native-older")
            XCTAssertEqual(calls[1].method, "threads/history/read"); XCTAssertTrue(calls[1].params["cursor"].isNull)
        }
    }
    func testUnrelatedNativeFailureDoesNotSwitchHistorySource() async throws {
        let transport = ScriptedTransport(steps: [.rejection("owner_uncertain")])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        do { _ = try await HistoryReader.read(transport: transport, chat: chat, source: .native, nativePaging: true, persistedFallback: true); XCTFail("Swallowed native failure") } catch {}
        let calls = await transport.requests(); XCTAssertEqual(calls.count, 1); XCTAssertEqual(calls.first?.method, "codex/request")
    }
    func testNativeSnapshotWithoutLaterEventsSurvivesOfflineStaleDiskUntilCatchup() throws {
        for status in ["inProgress", "completed"] {
            let confirmed = try HistoryMerge.apply(HistoryPage(turns: [turn("live", "Hello world", status: status)], watermark: EventCursor(epoch: "e", sequence: 12), source: .native), to: Timeline(), events: [], liveTurns: [], older: false)
            XCTAssertEqual(confirmed.liveTurns, ["live"])
            let restored = try JSONDecoder().decode(Timeline.self, from: JSONEncoder().encode(confirmed.timeline))
            let stale = try HistoryMerge.apply(HistoryPage(turns: [turn("live", "Hello")]), to: restored, events: [], liveTurns: restored.observedTurns ?? [], older: false)
            XCTAssertEqual(stale.timeline.items.first?.text, "Hello world")
            XCTAssertEqual(stale.timeline.completedTurns.contains("live"), status == "completed")
            XCTAssertEqual(stale.timeline.activeTurn, status == "completed" ? nil : "live")
            let caughtUp = try HistoryMerge.apply(HistoryPage(turns: [turn("live", "Hello world", status: "completed")]), to: stale.timeline, events: [], liveTurns: stale.liveTurns, older: false)
            XCTAssertTrue(caughtUp.liveTurns.isEmpty); XCTAssertNil(caughtUp.timeline.activeTurn)
        }
    }
    private func turn(_ id: String, _ text: String, status: String = "inProgress") -> JSON { ["id": .string(id), "status": .string(status), "items": [["id": .string("item-" + id), "type": "agentMessage", "text": .string(text)]]] }
    private func delta(_ text: String, sequence: Int64 = 11) -> JSON { ["cursor": ["epoch": "e", "sequence": .integer(sequence)], "event": ["method": "item/agentMessage/delta", "params": ["turnId": "live", "itemId": "item-live", "delta": .string(text)]]] }
    func testFencedSnapshotReplaysOnlyEventsAfterWatermark() throws {
        var current = Timeline(); current.snapshot([turn("live", "Hello")]); current.apply(delta(" world")["event"])
        let page = HistoryPage(turns: [turn("live", "Hello")], watermark: EventCursor(epoch: "e", sequence: 10), source: .native)
        let result = try HistoryMerge.apply(page, to: current, events: [delta("Hello", sequence: 10), delta(" world")], liveTurns: ["live"], older: false)
        XCTAssertEqual(result.timeline.items.first?.text, "Hello world")
        XCTAssertEqual(result.liveTurns, ["live"])
        let disk = try HistoryMerge.apply(HistoryPage(turns: [turn("live", "Hello")]), to: result.timeline, events: [], liveTurns: result.liveTurns, older: false)
        XCTAssertEqual(disk.timeline.items.first?.text, "Hello world")
    }
    func testUnfencedSnapshotDoesNotRollBackOrDuplicateLiveText() throws {
        var current = Timeline(); current.snapshot([turn("live", "Hello world")])
        for snapshot in ["Hello", "Hello world"] {
            let result = try HistoryMerge.apply(HistoryPage(turns: [turn("live", snapshot)]), to: current, events: [delta(" world")], liveTurns: ["live"], older: false)
            XCTAssertEqual(result.timeline.items.first?.text, "Hello world")
            XCTAssertEqual(result.timeline.activeTurn, "live")
        }
    }
    func testOlderPageOverlapKeepsTerminalStateAndNewerRow() throws {
        var current = Timeline(); current.snapshot([turn("live", "final", status: "completed")])
        let result = try HistoryMerge.apply(HistoryPage(turns: [turn("old", "older", status: "completed"), turn("live", "partial")]), to: current, events: [], liveTurns: [], older: true)
        XCTAssertEqual(result.timeline.items.map(\.text), ["older", "final"])
        XCTAssertNil(result.timeline.activeTurn)
        XCTAssertTrue(result.timeline.completedTurns.contains("live"))
    }
    func testUnfencedSnapshotCannotResurrectCompletedLiveTurn() throws {
        var current = Timeline(); current.snapshot([turn("live", "final", status: "completed")])
        let result = try HistoryMerge.apply(HistoryPage(turns: [turn("live", "partial")]), to: current, events: [], liveTurns: ["live"], older: false)
        XCTAssertNil(result.timeline.activeTurn); XCTAssertEqual(result.timeline.items.first?.text, "final")
    }
    func testCatchupReadsUntilOverlapAndRetainsOldestCursor() async throws {
        let transport = ScriptedTransport([
            ["thread": ["id": "thread"], "data": [turn("new", "new", status: "completed")], "nextCursor": "next", "historyEpoch": "disk"],
            ["thread": ["id": "thread"], "data": [turn("known", "known", status: "completed"), turn("older", "older", status: "completed")], "nextCursor": "oldest", "historyEpoch": "disk"]
        ])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "history:s", raw: [:])
        let page = try await HistoryReader.read(transport: transport, chat: chat, source: .persisted, knownTurns: ["known"])
        XCTAssertEqual(page.turns.map { $0["id"].string }, ["older", "known", "new"])
        XCTAssertEqual(page.next, "oldest")
        let calls = await transport.requests(); XCTAssertEqual(calls.count, 2); XCTAssertEqual(calls[1].params["cursor"], "next")
    }
    func testWrongThreadSnapshotIsRejected() async throws {
        let transport = ScriptedTransport([["thread": ["id": "other"], "data": []]])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        do { _ = try await HistoryReader.read(transport: transport, chat: chat, source: .persisted); XCTFail("Accepted wrong thread") } catch {}
    }
    func testNativeCatchupWithChangingFenceDoesNotRequestUnboundedSnapshot() async throws {
        let transport = ScriptedTransport([
            ["thread": ["id": "thread"]],
            ["data": [turn("live", "partial")], "nextCursor": "older", "pocketCursor": ["epoch": "e", "sequence": 10]],
            ["data": [turn("known", "old", status: "completed")], "pocketCursor": ["epoch": "e", "sequence": 11]],
            ["thread": ["id": "thread", "turns": [turn("known", "old", status: "completed"), turn("live", "final", status: "completed")]], "pocketCursor": ["epoch": "e", "sequence": 12]]
        ])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        do {
            _ = try await HistoryReader.read(transport: transport, chat: chat, source: .native, knownTurns: ["known"], nativePaging: true)
            XCTFail("Pages from different fences must not become one snapshot")
        } catch { XCTAssertEqual(error as? PocketError, .protocolFailure("history_changed")) }
        let calls = await transport.requests()
        XCTAssertEqual(calls.map { $0.params["method"].string }, ["thread/read", "thread/turns/list", "thread/turns/list"])
        XCTAssertFalse(calls.contains { $0.params["params"]["includeTurns"] == true })
    }

    func testUnstableNativeCatchupUsesPersistedPagesThroughOldestCachedTurn() async throws {
        for changedFence in [true, false] {
            var nativePage: JSON = ["data": [turn("recent", "native")], "nextCursor": "native-next"]
            if changedFence { nativePage["pocketCursor"] = ["epoch": "e", "sequence": 11] }
            let transport = ScriptedTransport([
                ["thread": ["id": "thread"]],
                ["data": [turn("live", "native")], "nextCursor": "native-older", "pocketCursor": ["epoch": "e", "sequence": 10]],
                nativePage,
                ["thread": ["id": "thread"], "data": [turn("recent", "saved")], "nextCursor": "disk-next", "historyEpoch": "disk", "version": "v2"],
                ["thread": ["id": "thread"], "data": [turn("old", "old", status: "completed")], "nextCursor": "disk-oldest", "historyEpoch": "disk"]
            ])
            let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
            let page = try await HistoryReader.read(transport: transport, chat: chat, source: .native, knownTurns: ["old", "recent"],
                                                   nativePaging: true, persistedFallback: true, oldestKnownTurn: "old")
            XCTAssertEqual(page.source, .persisted); XCTAssertNil(page.watermark)
            XCTAssertEqual(page.turns.map { $0["id"].string }, ["old", "recent"])
            XCTAssertEqual(page.next, "disk-oldest"); XCTAssertEqual(page.version, "v2")
            let calls = await transport.requests(), ids = await transport.commandIDs()
            XCTAssertEqual(calls.count, 5)
            XCTAssertEqual(calls.suffix(2).map { $0.params["limit"] }, [8, 8])
            XCTAssertTrue(calls[3].params["cursor"].isNull); XCTAssertTrue(calls[3].params["ifVersion"].isNull)
            XCTAssertEqual(calls[4].params["cursor"], "disk-next")
            XCTAssertFalse(calls.contains { $0.params["params"]["includeTurns"] == true })
            XCTAssertTrue(ids.allSatisfy { $0 == nil })
        }
    }
    func testMissingNativePagingChangesReaderThroughOldestCachedTurn() async throws {
        let wire = ScriptedTransport([
            ["thread": ["id": "thread"], "data": [turn("recent", "saved")], "nextCursor": "disk-next", "historyEpoch": "disk"],
            ["thread": ["id": "thread"], "data": [turn("old", "old", status: "completed")], "nextCursor": "disk-oldest", "historyEpoch": "disk"]
        ])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        let page = try await HistoryReader.read(transport: wire, chat: chat, source: .native, cursor: "native-older", knownTurns: ["old", "recent"],
                                               persistedFallback: true, oldestKnownTurn: "old")
        XCTAssertEqual(page.turns.map { $0["id"].string }, ["old", "recent"]); XCTAssertEqual(page.next, "disk-oldest")
        let calls = await wire.requests()
        XCTAssertEqual(calls.map(\.method), ["threads/history/read", "threads/history/read"])
        XCTAssertTrue(calls[0].params["cursor"].isNull); XCTAssertEqual(calls[1].params["cursor"], "disk-next")
    }

    func testFirstAndOlderPagesUseAndroidLimitsAndReadTimeout() async throws {
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        for source in [HistorySource.persisted, .native] {
            let page: JSON = ["thread": ["id": "thread"], "data": [], "pocketCursor": ["epoch": "e", "sequence": 1]]
            let wire = ScriptedTransport(source == .native ? [["thread": ["id": "thread"]], page, page] : [page, page])
            _ = try await HistoryReader.read(transport: wire, chat: chat, source: source, nativePaging: true)
            _ = try await HistoryReader.read(transport: wire, chat: chat, source: source, cursor: "older", nativePaging: true)
            let calls = await wire.requests()
            let pages = calls.filter { source == .persisted || $0.params["method"] == "thread/turns/list" }
            XCTAssertEqual(pages.map { source == .persisted ? $0.params["limit"] : $0.params["params"]["limit"] }, [8, 10])
            let timeouts = await wire.requestTimeouts(), ids = await wire.commandIDs()
            XCTAssertTrue(timeouts.allSatisfy { $0 == 30_000 }); XCTAssertTrue(ids.allSatisfy { $0 == nil })
        }
    }
    func testConditionalRefreshKeepsCachedRowsAndCursorWhenUnchanged() async throws {
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "history:s", raw: [:])
        let wire = ScriptedTransport([["notModified": true, "version": "v1"]])
        let page = try await HistoryReader.read(transport: wire, chat: chat, source: .persisted, refresh: true, ifVersion: "v1")
        XCTAssertTrue(page.notModified); XCTAssertEqual(page.version, "v1")
        var cached = Timeline(); cached.snapshot([turn("live", "kept")]); cached.cursor = EventCursor(epoch: "e", sequence: 4)
        let merged = try HistoryMerge.apply(page, to: cached, events: [], liveTurns: ["live"], older: false)
        XCTAssertEqual(merged.timeline.items, cached.items); XCTAssertEqual(merged.timeline.cursor, cached.cursor)
        XCTAssertEqual(merged.liveTurns, ["live"]); XCTAssertTrue(merged.keptPrefix)
        let calls = await wire.requests()
        XCTAssertEqual(calls.count, 1); XCTAssertEqual(calls[0].params["limit"], 1); XCTAssertEqual(calls[0].params["ifVersion"], "v1")
    }
    func testRefreshCatchesUpInSmallPagesAndKeepsFirstPageVersion() async throws {
        let wire = ScriptedTransport([
            ["thread": ["id": "thread"], "data": [turn("new", "new")], "nextCursor": "next", "historyEpoch": "disk", "version": "v2"],
            ["thread": ["id": "thread"], "data": [turn("known", "old", status: "completed")], "nextCursor": "oldest", "historyEpoch": "disk"]
        ])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "history:s", raw: [:])
        let page = try await HistoryReader.read(transport: wire, chat: chat, source: .persisted, knownTurns: ["known"], refresh: true, ifVersion: "v1")
        XCTAssertEqual(page.turns.map { $0["id"].string }, ["known", "new"])
        XCTAssertEqual(page.version, "v2"); XCTAssertEqual(page.readerEpoch, "disk"); XCTAssertEqual(page.next, "oldest")
        let calls = await wire.requests()
        XCTAssertEqual(calls.map { $0.params["limit"] }, [1, 8]); XCTAssertTrue(calls[1].params["ifVersion"].isNull)
    }
    func testChangedPersistedReaderCatchesUpToOldestCachedTurn() async throws {
        let wire = ScriptedTransport([
            ["thread": ["id": "thread"], "data": [turn("recent", "recent")], "nextCursor": "next", "historyEpoch": "disk", "version": "v2"],
            ["thread": ["id": "thread"], "data": [turn("old", "old", status: "completed")], "nextCursor": "disk-oldest", "historyEpoch": "disk"]
        ])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "history:s", raw: [:])
        let page = try await HistoryReader.read(transport: wire, chat: chat, source: .persisted, knownTurns: ["old", "recent"], refresh: true,
                                               previousEpoch: "native-generation", oldestKnownTurn: "old")
        XCTAssertEqual(page.turns.map { $0["id"].string }, ["old", "recent"]); XCTAssertEqual(page.next, "disk-oldest")
        let calls = await wire.requests(); XCTAssertEqual(calls.count, 2)
    }
    func testUnexpectedNotModifiedCannotEraseHistory() async throws {
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        for version in [String?.none, "other"] {
            let wire = ScriptedTransport([["notModified": true, "version": "v1"]])
            do { _ = try await HistoryReader.read(transport: wire, chat: chat, source: .persisted, refresh: true, ifVersion: version); XCTFail("Unproven version accepted") }
            catch { XCTAssertEqual(error as? PocketError, .protocolFailure("history_version")) }
        }
    }
    func testUnfencedNativePageUsesPersistedReaderWithoutFullRead() async throws {
        let wire = ScriptedTransport([["thread": ["id": "thread"]], ["data": [turn("live", "partial")]],
                                      ["thread": ["id": "thread"], "data": [turn("live", "saved")], "historyEpoch": "disk"]])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        let page = try await HistoryReader.read(transport: wire, chat: chat, source: .native, nativePaging: true, persistedFallback: true)
        XCTAssertEqual(page.source, .persisted)
        let calls = await wire.requests()
        XCTAssertEqual(calls.last?.method, "threads/history/read")
        XCTAssertFalse(calls.contains { $0.params["params"]["includeTurns"] == true })
    }
    func testMissingNativePagingUsesAvailablePersistedReader() async throws {
        let runtime = Runtime(["id": "r", "source": "cli", "online": true, "capabilities": ["thread/read"]])
        XCTAssertEqual(HistoryReader.preferredSource(runtime: runtime, persistedAvailable: true), .persisted)
        let wire = ScriptedTransport([["thread": ["id": "thread"], "data": []]])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        _ = try await HistoryReader.read(transport: wire, chat: chat, source: .native, cursor: "native-older", persistedFallback: true)
        let calls = await wire.requests(); XCTAssertEqual(calls.map(\.method), ["threads/history/read"])
        XCTAssertTrue(calls[0].params["cursor"].isNull)
    }
    func testLegacyPeerWithoutAnyPagingStillUsesItsExistingReadContract() async throws {
        let wire = ScriptedTransport([["thread": ["id": "thread", "turns": [turn("old", "legacy")]]]])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        let page = try await HistoryReader.read(transport: wire, chat: chat, source: .native)
        XCTAssertEqual(page.turns.first?["id"], "old")
        let calls = await wire.requests(); XCTAssertEqual(calls.count, 1); XCTAssertEqual(calls[0].params["params"]["includeTurns"], true)
    }
    func testSelectionChangeStopsCatchupBeforeNextPage() async throws {
        let wire = ScriptedTransport([["thread": ["id": "thread"], "data": [turn("new", "new")], "nextCursor": "next"]])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        do {
            _ = try await HistoryReader.read(transport: wire, chat: chat, source: .persisted, knownTurns: ["old"], validate: {
                if !(await wire.requests()).isEmpty { throw PocketError.staleConnection }
            })
            XCTFail("Abandoned selection continued reading")
        } catch { XCTAssertEqual(error as? PocketError, .staleConnection) }
        let calls = await wire.requests(); XCTAssertEqual(calls.count, 1)
    }
    func testOversizedPersistedPageShrinksWithoutAdvancingCursorOrWriting() async throws {
        let wire = ScriptedTransport(steps: [.rejection("payload_too_large"), .rejection("payload_too_large"),
            .reply(["thread": ["id": "thread"], "data": [turn("old", "kept")], "nextCursor": "next", "historyEpoch": "disk"])])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "history:s", raw: [:])
        let page = try await HistoryReader.read(transport: wire, chat: chat, source: .persisted, cursor: "older")
        XCTAssertEqual(page.next, "next"); XCTAssertEqual(page.turns.first?["id"], "old")
        let calls = await wire.requests(), ids = await wire.commandIDs()
        XCTAssertEqual(calls.map { $0.params["limit"] }, [10, 5, 2])
        XCTAssertTrue(calls.allSatisfy { $0.params["cursor"] == "older" && $0.method == "threads/history/read" })
        XCTAssertTrue(ids.allSatisfy { $0 == nil })
    }
    func testOversizedNativePageShrinksAndKeepsSmallerLimitForCatchup() async throws {
        let wire = ScriptedTransport(steps: [.reply(["thread": ["id": "thread"]]), .rejection("payload_too_large"),
            .reply(["data": [turn("new", "new")], "nextCursor": "next", "pocketCursor": ["epoch": "e", "sequence": 1]]),
            .reply(["data": [turn("known", "known")], "pocketCursor": ["epoch": "e", "sequence": 1]])])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        let page = try await HistoryReader.read(transport: wire, chat: chat, source: .native, knownTurns: ["known"], nativePaging: true)
        XCTAssertEqual(page.turns.map { $0["id"].string }, ["known", "new"])
        let calls = await wire.requests(), ids = await wire.commandIDs()
        XCTAssertEqual(calls.dropFirst().map { $0.params["params"]["limit"] }, [8, 4, 4])
        XCTAssertTrue(calls[2].params["params"]["cursor"].isNull); XCTAssertEqual(calls[3].params["params"]["cursor"], "next")
        XCTAssertFalse(calls.contains { $0.params["params"]["includeTurns"] == true }); XCTAssertTrue(ids.allSatisfy { $0 == nil })
    }
    func testSingleOversizedTurnStopsAtOneWithoutFullFallback() async throws {
        let wire = ScriptedTransport(steps: Array(repeating: .rejection("payload_too_large"), count: 4))
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "history:s", raw: [:])
        do { _ = try await HistoryReader.read(transport: wire, chat: chat, source: .persisted); XCTFail("An oversized turn is not empty history") }
        catch { XCTAssertEqual((error as? any WireRejection)?.code, "payload_too_large") }
        let calls = await wire.requests(); XCTAssertEqual(calls.map { $0.params["limit"] }, [8, 4, 2, 1])
    }
    func testPageTimeoutDoesNotShrinkOrReplayTheRequest() async throws {
        let wire = ScriptedTransport(steps: [.rejection("request_timeout")])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "history:s", raw: [:])
        do { _ = try await HistoryReader.read(transport: wire, chat: chat, source: .persisted); XCTFail("Timeout was swallowed") }
        catch { XCTAssertEqual((error as? any WireRejection)?.code, "request_timeout") }
        let calls = await wire.requests(); XCTAssertEqual(calls.count, 1)
    }
    func testUnfencedMissingLiveTurnsKeepObservedOrder() throws {
        var current = Timeline(); current.snapshot([turn("one", "1", status: "completed"), turn("two", "2", status: "completed"), turn("three", "3")])
        let result = try HistoryMerge.apply(HistoryPage(turns: []), to: current, events: [], liveTurns: ["three", "one", "two"], older: false)
        XCTAssertEqual(result.timeline.items.map(\.text), ["1", "2", "3"])
    }
    func testLateStartAndDeltaCannotReplaceCompletedRow() {
        var current = Timeline(); current.snapshot([turn("live", "final", status: "completed")])
        current.apply(["method": "item/started", "params": ["turnId": "live", "item": ["id": "item-live", "type": "agentMessage", "text": ""]]])
        current.apply(delta(" duplicate")["event"])
        XCTAssertEqual(current.items.first?.text, "final"); XCTAssertNil(current.activeTurn)
    }
    func testObservedTurnsSurviveCacheRestartAndOlderCachesStillDecode() throws {
        var current = Timeline(); current.snapshot([turn("live", "Hello")]); current.apply(delta(" world")["event"])
        let saved = try JSONEncoder().encode(current)
        let restored = try JSONDecoder().decode(Timeline.self, from: saved)
        XCTAssertEqual(restored.observedTurns, ["live"])
        let result = try HistoryMerge.apply(HistoryPage(turns: [turn("live", "Hello")]), to: restored, events: [], liveTurns: restored.observedTurns ?? [], older: false)
        XCTAssertEqual(result.timeline.items.first?.text, "Hello world")
        let legacy: JSON = ["items": [], "completedTurns": []]
        let decoded = try JSONDecoder().decode(Timeline.self, from: Data(legacy.encoded().utf8))
        XCTAssertNil(decoded.observedTurns)
    }
    func testUnfencedCompleteRecordSettlesMissedTerminalOnlyWhenItContainsLiveText() throws {
        var current = Timeline(); current.snapshot([turn("live", "Hello world")])
        let complete = try HistoryMerge.apply(HistoryPage(turns: [turn("live", "Hello world!", status: "completed")]), to: current, events: [], liveTurns: ["live"], older: false)
        XCTAssertNil(complete.timeline.activeTurn); XCTAssertEqual(complete.timeline.items.first?.text, "Hello world!")
        let stale = try HistoryMerge.apply(HistoryPage(turns: [turn("live", "Hello", status: "completed")]), to: current, events: [], liveTurns: ["live"], older: false)
        XCTAssertEqual(stale.timeline.activeTurn, "live"); XCTAssertEqual(stale.timeline.items.first?.text, "Hello world")
    }
}
