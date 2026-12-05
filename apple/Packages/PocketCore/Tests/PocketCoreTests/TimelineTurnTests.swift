import XCTest
@testable import PocketCore

final class TimelineTurnTests: XCTestCase {
    func testOldCacheDecodesWithoutInventingSuccessfulTurns() throws {
        let old: JSON = ["items": [], "completedTurns": ["failed-or-completed"], "observedTurns": ["failed-or-completed"]]
        let value = try JSONDecoder().decode(Timeline.self, from: JSONEncoder().encode(old))
        XCTAssertEqual(value.completedTurns, ["failed-or-completed"])
        XCTAssertTrue(value.turns.isEmpty)
        let restored = try JSONDecoder().decode(Timeline.self, from: JSONEncoder().encode(value))
        XCTAssertTrue(restored.turns.isEmpty)
    }

    func testNativeStatusAndRootRemainDistinctAcrossCacheRoundtrip() throws {
        var value = Timeline()
        value.snapshot([
            ["id": "root", "status": "completed", "startedAt": 100, "completedAt": 102, "items": []],
            ["id": "child", "rootTurnId": "root", "status": "failed", "durationMs": 20, "items": []],
            ["id": "stopped", "status": "interrupted", "items": []]
        ])
        let restored = try JSONDecoder().decode(Timeline.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(restored.turns["root"]?.elapsedMilliseconds, 2000)
        XCTAssertEqual(restored.turns["child"]?.rootID, "root")
        XCTAssertEqual(restored.turns["child"]?.status, "failed")
        XCTAssertEqual(restored.turns["stopped"]?.status, "interrupted")
        XCTAssertEqual(restored.completedTurns, ["root", "child", "stopped"])
    }

    func testStartedCannotResurrectTerminalMetadata() {
        var value = Timeline()
        value.apply(["method": "turn/started", "params": ["turn": ["id": "t", "rootTurnId": "root"]]])
        value.apply(["method": "turn/completed", "params": ["turn": ["id": "t", "status": "failed"]]])
        value.apply(["method": "turn/started", "params": ["turn": ["id": "t"]]])
        XCTAssertNil(value.activeTurn)
        XCTAssertEqual(value.turns["t"]?.status, "failed")
        XCTAssertEqual(value.turns["t"]?.rootID, "root")
    }

    func testOnlyConfirmedSteerCreatesObservedLink() {
        var value = Timeline()
        value.recordConfirmedSteer(expectedTurn: "a", returnedTurn: "")
        XCTAssertTrue(value.turns.isEmpty)
        value.recordConfirmedSteer(expectedTurn: "a", returnedTurn: "b")
        value.apply(["method": "turn/started", "params": ["turn": ["id": "b"]]])
        XCTAssertEqual(value.turns["b"]?.observedParentID, "a")
    }

    func testPagingKeepsTerminalMetadataAndAddsItemlessAncestors() throws {
        var value = Timeline()
        value.snapshot([turn("new", status: "failed", text: "latest")])
        let page = HistoryPage(turns: [
            ["id": "root", "status": "completed", "items": []],
            turn("old", status: "completed", text: "older", root: "root"),
            turn("new", status: "inProgress", text: "stale")
        ])
        let merged = try HistoryMerge.apply(page, to: value, events: [], liveTurns: [], older: true).timeline
        XCTAssertEqual(merged.turns["root"]?.status, "completed")
        XCTAssertEqual(merged.turns["old"]?.rootID, "root")
        XCTAssertEqual(merged.turns["new"]?.status, "failed")
        XCTAssertEqual(merged.items.map(\.text), ["older", "latest"])
        XCTAssertNil(merged.activeTurn)
    }

    func testUnfencedStaleDiskCannotDowngradeObservedStatusOrLosePrefixMetadata() throws {
        var value = Timeline()
        value.snapshot([turn("prefix", status: "completed", text: "old"), turn("live", status: "failed", text: "latest", root: "prefix")])
        let merged = try HistoryMerge.apply(HistoryPage(turns: [turn("live", status: "completed", text: "stale")]), to: value, events: [], liveTurns: ["live"], older: false).timeline
        XCTAssertEqual(merged.turns["live"]?.status, "failed")
        XCTAssertEqual(merged.turns["live"]?.rootID, "prefix")
        XCTAssertEqual(merged.turns["prefix"]?.status, "completed")
        XCTAssertEqual(merged.items.last?.text, "latest")
    }

    func testNativeTimingOmissionRetainsSameTurnButRunningDoesNotInheritCompletion() {
        var value = Timeline()
        value.snapshot([["id": "t", "status": "completed", "startedAt": 10, "completedAt": 12, "durationMs": 2000, "items": []]])
        value.snapshot([["id": "t", "status": "inProgress", "items": []]])
        XCTAssertEqual(value.turns["t"]?.startedAtMilliseconds, 10000)
        XCTAssertNil(value.turns["t"]?.completedAtMilliseconds)
        XCTAssertNil(value.turns["t"]?.durationMilliseconds)
    }

    func testItemlessObservedFailureCannotBecomeSuccessfulFromStaleDisk() throws {
        var value = Timeline()
        value.snapshot([["id": "empty", "status": "failed", "items": []]])
        let merged = try HistoryMerge.apply(HistoryPage(turns: [["id": "empty", "status": "completed", "items": []]]),
                                           to: value, events: [], liveTurns: ["empty"], older: false).timeline
        XCTAssertEqual(merged.turns["empty"]?.status, "failed")
    }

    private func turn(_ id: String, status: String, text: String, root: String? = nil) -> JSON {
        var value: JSON = ["id": .string(id), "status": .string(status), "items": [["id": "item", "type": "agentMessage", "text": .string(text)]]]
        if let root { value["rootTurnId"] = .string(root) }
        return value
    }
}
