import XCTest
@testable import PocketCore

actor ScriptedTransport: PocketTransport {
    enum Step: Sendable { case reply(JSON), rejection(String) }
    private var replies: [Step]
    private var recorded: [WireAction] = []
    private var mutationIDs: [String?] = []
    init(_ replies: [JSON]) { self.replies = replies.map(Step.reply) }
    init(steps: [Step]) { self.replies = steps }
    func connect(config: JSON) async throws {}
    func disconnect() async {}
    func nextEvent() async throws -> JSON? { nil }
    func request(method: String, params: JSON, commandID: String?, timeout: UInt32) async throws -> JSON {
        recorded.append(WireAction(method, params))
        mutationIDs.append(commandID)
        guard !replies.isEmpty else { throw PocketError.protocolFailure("unexpected_request") }
        switch replies.removeFirst() {
        case .reply(let value): return value
        case .rejection(let code): throw TestWireRejection(code: code)
        }
    }
    func requests() -> [WireAction] { recorded }
    func commandIDs() -> [String?] { mutationIDs }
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
        do { _ = try await HistoryReader.read(transport: transport, chat: chat, source: .native, persistedFallback: true); XCTFail("Swallowed native failure") } catch {}
        let calls = await transport.requests(); XCTAssertEqual(calls.count, 1)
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
    func testNativeCatchupWithChangingFenceUsesSingleAuthoritativeSnapshot() async throws {
        let transport = ScriptedTransport([
            ["thread": ["id": "thread"]],
            ["data": [turn("live", "partial")], "nextCursor": "older", "pocketCursor": ["epoch": "e", "sequence": 10]],
            ["data": [turn("known", "old", status: "completed")], "pocketCursor": ["epoch": "e", "sequence": 11]],
            ["thread": ["id": "thread", "turns": [turn("known", "old", status: "completed"), turn("live", "final", status: "completed")]], "pocketCursor": ["epoch": "e", "sequence": 12]]
        ])
        let chat = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        let page = try await HistoryReader.read(transport: transport, chat: chat, source: .native, knownTurns: ["known"], nativePaging: true)
        XCTAssertEqual(page.turns.last?["items"].array.first?["text"], "final")
        XCTAssertEqual(page.watermark, EventCursor(epoch: "e", sequence: 12))
        let calls = await transport.requests()
        XCTAssertEqual(calls.map { $0.params["method"].string }, ["thread/read", "thread/turns/list", "thread/turns/list", "thread/read"])
        XCTAssertEqual(calls.last?.params["params"]["includeTurns"], true)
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
