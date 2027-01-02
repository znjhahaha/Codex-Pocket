import XCTest
@testable import PocketCore

final class MessageTimestampTests: XCTestCase {
    private func item(_ id: String, _ turn: String, _ raw: [String: JSON] = [:]) -> TimelineItem {
        var values: [String: JSON] = ["id": .string(id), "type": "userMessage"]
        for (key, value) in raw { values[key] = value }
        return TimelineItem(turnID: turn, raw: .object(values))
    }

    func testOwnTimestampsWinAndUnitsAreReadFromTheFieldName() {
        let ms = item("a", "t", ["sentAtMs": .integer(1_700_000_000_000)])
        XCTAssertEqual(messageTimestamp(ms, nil), MessageTimestamp(epochMillis: 1_700_000_000_000))
        let seconds = item("b", "t", ["createdAt": .integer(1_700_000_000)])
        XCTAssertEqual(messageTimestamp(seconds, nil), MessageTimestamp(epochMillis: 1_700_000_000_000))
        let iso = item("c", "t", ["timestamp": "2024-03-01T12:00:00.500Z"])
        XCTAssertEqual(messageTimestamp(iso, nil), MessageTimestamp(epochMillis: 1_709_294_400_500))
        XCTAssertNil(messageTimestamp(item("d", "t", ["sentAtMs": .integer(0)]), nil))
        XCTAssertEqual(messageTimestamp(item("e", "t", ["sentAt": .integer(99)]), nil), MessageTimestamp(epochMillis: 99_000), "seconds below the millisecond threshold scale up")
        XCTAssertNil(messageTimestamp(item("f", "t", ["sentAtMs": .integer(32_503_680_000_000)]), nil), "dates beyond the supported range are ignored")
    }

    func testUserMessageUsesItsStartedAtThenOnlyTheInitiatingTurnStart() {
        let started = item("a", "t", ["startedAtMs": .integer(1_700_000_000_500)])
        XCTAssertEqual(messageTimestamp(started, nil), MessageTimestamp(epochMillis: 1_700_000_000_500))
        var timeline = Timeline()
        timeline.items = [item("first", "t"), item("second", "t")]
        timeline.turns["t"] = TimelineTurn(["id": "t", "startedAt": 1_700_000_000])
        XCTAssertEqual(messageTimestamp(timeline.items[0], timeline), MessageTimestamp(epochMillis: 1_700_000_000_000, fromTurnStart: true))
        XCTAssertNil(messageTimestamp(timeline.items[1], timeline))
    }

    func testAgentMessagesOnlyUseTheirOwnTimestamps() {
        var timeline = Timeline()
        var raw: JSON = ["id": "m", "type": "agentMessage", "text": "hi"]
        timeline.items = [TimelineItem(turnID: "t", raw: raw)]
        timeline.turns["t"] = TimelineTurn(["id": "t", "startedAt": 1_700_000_000])
        XCTAssertNil(messageTimestamp(timeline.items[0], timeline))
        raw["createdAtMs"] = 1_700_000_000_000
        timeline.items = [TimelineItem(turnID: "t", raw: raw)]
        XCTAssertEqual(messageTimestamp(timeline.items[0], timeline), MessageTimestamp(epochMillis: 1_700_000_000_000))
    }
}
