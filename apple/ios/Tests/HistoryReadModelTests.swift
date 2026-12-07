import XCTest
import PocketCore
@testable import CodexPocket

private actor HistoryModelTransport: PocketTransport {
    enum Step: Sendable { case reply(JSON), rejection(String) }
    var replies: [Step]
    var calls: [WireAction] = []
    var ids: [String?] = []
    var onRequest: (@Sendable () async -> Void)?
    init(_ replies: [JSON]) { self.replies = replies.map(Step.reply) }
    init(steps: [Step]) { self.replies = steps }
    func connect(config: JSON) async throws {}
    func disconnect() async {}
    func nextEvent() async throws -> JSON? { nil }
    func request(method: String, params: JSON, commandID: String?, timeout: UInt32) async throws -> JSON {
        calls.append(WireAction(method, params)); ids.append(commandID)
        guard !replies.isEmpty else { throw PocketError.protocolFailure("unexpected_request") }
        let step = replies.removeFirst()
        await onRequest?()
        switch step {
        case .reply(let value): return value
        case .rejection(let code): throw DefiniteRejection(code: code)
        }
    }
    func recorded() -> [WireAction] { calls }
    func commandIDs() -> [String?] { ids }
    func afterRequest(_ action: @escaping @Sendable () async -> Void) { onRequest = action }
}

final class HistoryReadModelTests: XCTestCase {
    private var turn: JSON { ["id": "t", "status": "completed", "items": [["id": "i", "type": "agentMessage", "text": "kept"]]] }
    private var disk: JSON { ["thread": ["id": "thread"], "data": .array([turn]), "nextCursor": "older", "version": "v1", "historyEpoch": "disk"] }
    @MainActor private func makeModel(_ wire: HistoryModelTransport, native: Bool = false) -> PocketModel {
        let model = PocketModel()
        model.connection = WireConnection(testing: wire); model.online = true
        model.selected = Chat(key: ThreadKey(computer: "c", store: "s", thread: "thread"), runtimeID: "r", raw: [:])
        model.capabilities = ["threads/history/read"]
        model.runtimes = [Runtime(["id": "r", "source": native ? "cli" : "desktop", "online": true, "capabilities": ["thread/read", "thread/turns/list"]])]
        return model
    }
    @MainActor func testUnchangedRefreshPreservesRowsAndOlderCursor() async throws {
        let wire = HistoryModelTransport([disk, ["notModified": true, "version": "v1"]]), model = makeModel(wire)
        try await model.loadHistory()
        let rows = model.timeline.items, cursor = model.nextTurns
        try await model.refreshSelected(refresh: true)
        XCTAssertEqual(model.timeline.items, rows); XCTAssertEqual(model.nextTurns, cursor)
        let calls = await wire.recorded(), ids = await wire.commandIDs()
        XCTAssertEqual(calls.map { $0.params["limit"] }, [8, 1]); XCTAssertEqual(calls.last?.params["ifVersion"], "v1")
        XCTAssertTrue(ids.allSatisfy { $0 == nil }); XCTAssertTrue(model.outbox.isEmpty)
    }
    @MainActor func testReconnectDoesNotReusePreviousConnectionsVersion() async throws {
        let wire = HistoryModelTransport([disk, disk]), model = makeModel(wire)
        try await model.loadHistory(); model.generation += 1
        try await model.refreshSelected(refresh: true)
        let calls = await wire.recorded()
        XCTAssertEqual(calls.map { $0.params["limit"] }, [8, 8]); XCTAssertTrue(calls.last!.params["ifVersion"].isNull)
    }
    @MainActor func testNewTransportDoesNotReusePreviousVersionsWithoutRereading() async throws {
        let first = HistoryModelTransport([disk]), model = makeModel(first)
        try await model.loadHistory()
        let replacement = HistoryModelTransport([disk]); model.connection = WireConnection(testing: replacement)
        try await model.refreshSelected(refresh: true)
        let calls = await replacement.recorded()
        XCTAssertEqual(calls.first?.params["limit"], 8); XCTAssertTrue(calls[0].params["ifVersion"].isNull)
    }
    @MainActor func testOldConnectionsReadFailureCannotReplaceCurrentState() async throws {
        let wire = HistoryModelTransport(steps: [.rejection("request_timeout")]), model = makeModel(wire)
        await wire.afterRequest { @MainActor in model.generation += 1; model.historyError = "new connection" }
        do { try await model.loadHistory(); XCTFail("Old connection accepted") }
        catch { XCTAssertEqual(error as? PocketError, .staleConnection) }
        XCTAssertEqual(model.historyError, "new connection")
    }
    @MainActor func testResyncInvalidatesAnInFlightSnapshotBeforeItCanPublish() async throws {
        let wire = HistoryModelTransport([disk]), model = makeModel(wire)
        await wire.afterRequest { @MainActor in model.invalidateHistory() }
        model.nextTurns = "kept-cursor"
        do { try await model.loadHistory(); XCTFail("Invalidated snapshot accepted") }
        catch { XCTAssertEqual(error as? PocketError, .staleConnection) }
        XCTAssertTrue(model.timeline.items.isEmpty); XCTAssertEqual(model.nextTurns, "kept-cursor")
    }
    @MainActor func testRefreshKeepsOlderCursorFromLoadedPrefix() async throws {
        var initial = disk
        initial["data"] = .array([turn, ["id": "old", "status": "completed", "items": [["id": "older-item", "type": "agentMessage", "text": "older"]]]])
        var tail = disk; tail["nextCursor"] = "tail-cursor"; tail["version"] = "v2"
        let wire = HistoryModelTransport([initial, tail]), model = makeModel(wire)
        try await model.loadHistory(); try await model.refreshSelected(refresh: true)
        XCTAssertEqual(model.timeline.items.map(\.text), ["older", "kept"]); XCTAssertEqual(model.nextTurns, "older")
    }
    @MainActor func testSingleOversizedTurnKeepsCacheAndDoesNotMarkVersionFresh() async throws {
        let wire = HistoryModelTransport(steps: [.reply(disk), .rejection("payload_too_large"), .reply(disk)])
        let model = makeModel(wire); try await model.loadHistory()
        do { try await model.refreshSelected(refresh: true); XCTFail("Oversized turn was accepted") } catch {}
        XCTAssertEqual(model.timeline.items.first?.text, "kept"); XCTAssertEqual(model.nextTurns, "older")
        XCTAssertTrue(model.historyError?.contains("上限") == true); XCTAssertTrue(model.online)
        try await model.refreshSelected(refresh: true)
        let calls = await wire.recorded(), ids = await wire.commandIDs()
        XCTAssertEqual(calls.map { $0.params["limit"] }, [8, 1, 8]); XCTAssertTrue(calls[2].params["ifVersion"].isNull)
        XCTAssertTrue(ids.allSatisfy { $0 == nil })
    }
    @MainActor func testNativeEventsDoNotCausePeriodicSnapshotReads() async throws {
        let wire = HistoryModelTransport([["thread": ["id": "thread"]], ["data": .array([turn]), "pocketCursor": ["epoch": "e", "sequence": 1]]])
        let model = makeModel(wire, native: true)
        try await model.loadHistory()
        try await model.refreshSelected(refresh: true); try await model.refreshSelected(refresh: true)
        let calls = await wire.recorded()
        XCTAssertEqual(calls.map { $0.params["method"].string }, ["thread/read", "thread/turns/list"])
    }
    @MainActor func testChangingNativeFenceFallsBackWithoutLosingLiveEventsOrCachedPrefix() async throws {
        func historyTurn(_ id: String, _ text: String, status: String = "completed") -> JSON {
            ["id": .string(id), "status": .string(status), "items": [["id": .string("item-" + id), "type": "agentMessage", "text": .string(text)]]]
        }
        for diskHasOldest in [true, false] {
            let old = historyTurn("old", "old"), recent = historyTurn("recent", "recent")
            let live = historyTurn("live", "Hello", status: "inProgress")
            let wire = HistoryModelTransport([
                ["thread": ["id": "thread"]],
                ["data": [historyTurn("new", "new")], "nextCursor": "native-next", "pocketCursor": ["epoch": "e", "sequence": 10]],
                ["data": .array([recent]), "pocketCursor": ["epoch": "e", "sequence": 11]],
                ["thread": ["id": "thread"], "data": .array([live, historyTurn("new", "new"), recent]), "nextCursor": "disk-next", "historyEpoch": "disk", "version": "v2"],
                ["thread": ["id": "thread"], "data": .array(diskHasOldest ? [old] : []), "nextCursor": diskHasOldest ? "disk-oldest" : .null, "historyEpoch": "disk"]
            ])
            let model = makeModel(wire, native: true)
            model.timeline.snapshot([old, recent, live]); model.timeline.cursor = EventCursor(epoch: "e", sequence: 10)
            model.cursors["r"] = EventCursor(epoch: "e", sequence: 10); model.liveTurns = ["live"]
            model.historySource = .native; model.historyReaderEpoch = "e"; model.nextTurns = "native-older"
            await wire.afterRequest { @MainActor in
                // Deliver an event while persisted catch-up is in flight, through the real model path.
                guard (await wire.recorded()).count == 4 else { return }
                do {
                    try await model.consumeEvent(["runtimeId": "r", "cursor": ["epoch": "e", "sequence": 11],
                        "event": ["method": "item/agentMessage/delta", "params": ["threadId": "thread", "turnId": "live", "itemId": "item-live", "delta": " world"]]])
                } catch { XCTFail("Live event failed: \(error)") }
            }
            try await model.loadHistory()
            XCTAssertEqual(model.timeline.items.map(\.text), ["old", "recent", "new", "Hello world"])
            XCTAssertEqual(model.timeline.activeTurn, "live"); XCTAssertEqual(model.liveTurns, ["live"])
            XCTAssertEqual(model.timeline.cursor, EventCursor(epoch: "e", sequence: 11))
            XCTAssertEqual(model.nextTurns, diskHasOldest ? "disk-oldest" : .null)
            XCTAssertEqual(model.historySource, .persisted); XCTAssertEqual(model.historyReaderEpoch, "disk")
            XCTAssertEqual(model.historyVersion, "v2"); XCTAssertNotNil(model.historyVerifiedContext); XCTAssertNil(model.historyError)
            let calls = await wire.recorded(), ids = await wire.commandIDs()
            XCTAssertEqual(calls.count, 5); XCTAssertEqual(calls.suffix(2).map { $0.params["limit"] }, [8, 8])
            XCTAssertTrue(calls[3].params["cursor"].isNull); XCTAssertEqual(calls[4].params["cursor"], "disk-next")
            XCTAssertFalse(calls.contains { $0.params["params"]["includeTurns"] == true })
            XCTAssertTrue(ids.allSatisfy { $0 == nil }); XCTAssertTrue(model.outbox.isEmpty)
        }
    }
    @MainActor func testChangedNativeOwnerMustReadBeforeUsingItsEvents() async throws {
        let metadata: JSON = ["thread": ["id": "thread"]]
        let page: JSON = ["data": .array([turn]), "pocketCursor": ["epoch": "e", "sequence": 1]]
        let wire = HistoryModelTransport([metadata, page, metadata, page]), model = makeModel(wire, native: true)
        try await model.loadHistory()
        model.selected?.runtimeID = "r2"
        model.runtimes = [Runtime(["id": "r2", "source": "cli", "online": true, "capabilities": ["thread/read", "thread/turns/list"]])]
        try await model.refreshSelected(refresh: true)
        let calls = await wire.recorded(); XCTAssertEqual(calls.count, 4); XCTAssertEqual(calls.last?.params["runtimeId"], "r2")
    }
    @MainActor func testResyncWithSnapshotRequiredReadsHistoryOnce() async throws {
        let wire = HistoryModelTransport([["events": [], "cursors": [:], "snapshotRequired": ["r"]], disk]), model = makeModel(wire)
        try await model.receive(["method": "pocket/resync", "params": [:]])
        let calls = await wire.recorded()
        XCTAssertEqual(calls.map(\.method), ["sync", "threads/history/read"])
        XCTAssertEqual(model.timeline.items.first?.text, "kept")
    }
    @MainActor func testEventGapWithSnapshotRequiredReadsHistoryOnce() async throws {
        let wire = HistoryModelTransport([["events": [], "cursors": ["r": ["epoch": "e", "sequence": 3]], "snapshotRequired": ["r"]], disk])
        let model = makeModel(wire); model.cursors["r"] = EventCursor(epoch: "e", sequence: 1)
        try await model.consumeEvent(["runtimeId": "r", "cursor": ["epoch": "e", "sequence": 3], "event": ["method": "turn/completed", "params": ["threadId": "thread"]]])
        let calls = await wire.recorded(); XCTAssertEqual(calls.map(\.method), ["sync", "threads/history/read"])
    }
    @MainActor func testHistoryFailureDuringResyncDoesNotDropAuthenticatedConnectionOrCache() async throws {
        let wire = HistoryModelTransport([["events": [], "cursors": [:], "snapshotRequired": ["r"]]])
        let model = makeModel(wire); model.timeline.snapshot([turn]); model.nextTurns = "kept-cursor"
        try await model.receive(["method": "pocket/resync", "params": [:]])
        XCTAssertTrue(model.online); XCTAssertNotNil(model.connection); XCTAssertNotNil(model.historyError)
        XCTAssertEqual(model.timeline.items.first?.text, "kept"); XCTAssertEqual(model.nextTurns, "kept-cursor")
    }
    @MainActor func testReaderEpochChangeReplacesOpaqueCursor() async throws {
        var changed = disk; changed["historyEpoch"] = "new-reader"; changed["nextCursor"] = "new-cursor"
        let wire = HistoryModelTransport([disk, changed]), model = makeModel(wire)
        try await model.loadHistory(); model.nextTurns = "previous-reader-cursor"
        try await model.refreshSelected(refresh: true)
        XCTAssertEqual(model.nextTurns, "new-cursor")
    }
}
