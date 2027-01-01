import XCTest
import PocketCore
@testable import CodexPocket

/// What a find in the open conversation looks through, the order of what it finds, and where a message sits among the transcript's rows.
final class ConversationFindTests: XCTestCase {
    private func asked(_ turn: String, _ text: String, id: String = "u") -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": .string(id), "type": "userMessage", "content": [["type": "text", "text": .string(text)]]], complete: true)
    }
    private func said(_ turn: String, _ text: String, id: String = "a", commentary: Bool = false) -> TimelineItem {
        var raw: JSON = ["id": .string(id), "type": "agentMessage", "text": .string(text)]
        if commentary { raw["phase"] = "commentary" }
        return TimelineItem(turnID: turn, raw: raw, complete: true)
    }
    private func ran(_ turn: String, _ command: String, _ output: String = "") -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": "c", "type": "commandExecution", "command": .string(command), "aggregatedOutput": .string(output), "exitCode": 0, "status": "completed"], complete: true)
    }
    private func thought(_ turn: String, _ text: String) -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": "r", "type": "reasoning", "summary": [.string(text)]], complete: true)
    }
    private func timeline(_ items: [TimelineItem]) -> Timeline {
        var value = Timeline()
        value.items = items
        let turns = Set(items.map(\.turnID))
        value.completedTurns = turns
        value.turns = Dictionary(uniqueKeysWithValues: turns.map { ($0, TimelineTurn([:], id: $0, status: "completed")) })
        return value
    }
    private func rows(_ timeline: Timeline, expanded: Set<String> = []) -> [FindRow] {
        ConversationPresentation.rows(timeline, expanded: expanded).map { FindRow(id: $0.id, items: $0.items, folded: $0.processID != nil) }
    }
    private func match(_ item: TimelineItem, row: String? = nil) -> FindMatch { FindMatch(item: item.id, row: row ?? item.id) }

    func testOnlyWhatWasAskedAndAnsweredIsLookedThroughInTheOrderOfTheTranscript() {
        let first = asked("t1", "Where is the needle?")
        let command = ran("t1", "grep needle src", "src/a.kt: needle")
        let thinking = thought("t1", "The needle must be in src")
        let answer = said("t1", "The Needle is in src/a.kt")
        let second = asked("t2", "nothing of the sort")
        let other = said("t2", "No NEEDLE here")
        // The turn that ended well is folded round its command; what was asked and its answer keep rows of their own.
        var open = timeline([first, command, thinking, answer, second, other])
        open.activeTurn = "t2"; open.completedTurns = ["t1"]
        open.turns["t2"] = TimelineTurn([:], id: "t2", status: "inProgress")
        let found = ConversationFinds.matches(rows: rows(open), query: "needle")
        XCTAssertEqual(found.map(\.item), [first.id, answer.id, other.id])
        XCTAssertEqual(found.map(\.item), found.map(\.row), "each is shown by a row of its own")
        XCTAssertTrue(ConversationFinds.matches(rows: rows(open), query: "grep").isEmpty)
        XCTAssertTrue(ConversationFinds.matches(rows: [], query: "needle").isEmpty)
    }

    func testAMessageInsideAFoldIsAtTheFoldUntilItIsOpenedAndThenAtItsOwnRow() {
        let first = asked("t1", "find the needle")
        let note = said("t1", "Looking for the needle", id: "n", commentary: true)
        let command = ran("t1", "grep needle")
        let answer = said("t1", "The needle is found")
        let done = timeline([first, note, command, answer])
        let fold = "process:t1"
        let closed = rows(done)
        XCTAssertEqual(closed.map(\.id), [first.id, fold, answer.id])
        XCTAssertEqual(ConversationFinds.matches(rows: closed, query: "needle"), [match(first), match(note, row: fold), match(answer)])
        XCTAssertEqual(ConversationFinds.row(rows: closed, item: note.id), fold)
        // Opened, the fold still holds its messages; the row inside it is where the message is, in the same place of the order.
        let opened = rows(done, expanded: [fold])
        XCTAssertTrue(opened.contains { $0.id == note.id })
        XCTAssertEqual(ConversationFinds.matches(rows: opened, query: "needle"), [match(first), match(note), match(answer)])
        XCTAssertEqual(ConversationFinds.row(rows: opened, item: note.id), note.id)
        XCTAssertEqual(ConversationFinds.row(rows: opened, item: answer.id), answer.id)
        // A command is no message, but it has a row all the same: a search may name one.
        XCTAssertEqual(ConversationFinds.row(rows: closed, item: command.id), fold)
        XCTAssertNil(ConversationFinds.row(rows: closed, item: "[\"t9\",\"a\"]"))
    }
}
