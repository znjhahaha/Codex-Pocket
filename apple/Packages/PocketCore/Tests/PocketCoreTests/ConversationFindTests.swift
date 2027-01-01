import XCTest
@testable import PocketCore

/// What a find in the open conversation looks for, the order of what it finds, and which match the reader is at as that changes.
final class ConversationFindTests: XCTestCase {
    private func asked(turn: String, text: String, id: String = "u") -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": .string(id), "type": "userMessage", "content": [["type": "text", "text": .string(text)]]], complete: true)
    }
    private func said(turn: String, text: String, id: String = "a", commentary: Bool = false) -> TimelineItem {
        var raw: JSON = ["id": .string(id), "type": "agentMessage", "text": .string(text)]
        if commentary { raw["phase"] = "commentary" }
        return TimelineItem(turnID: turn, raw: raw, complete: true)
    }
    private func ran(turn: String, command: String, output: String = "") -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": "c", "type": "commandExecution", "command": .string(command), "aggregatedOutput": .string(output), "exitCode": 0, "status": "completed"], complete: true)
    }
    private func thought(turn: String, text: String) -> TimelineItem {
        TimelineItem(turnID: turn, raw: ["id": "r", "type": "reasoning", "summary": [.string(text)]], complete: true)
    }
    private func row(_ item: TimelineItem, folded: Bool = false) -> FindRow { FindRow(id: item.id, items: [item], folded: folded) }
    private func match(_ item: TimelineItem, row: String? = nil) -> FindMatch { FindMatch(item: item.id, row: row ?? item.id) }

    func testWordsAreLookedForFromTwoCharactersOnAndWithoutTheSpacesAroundThem() {
        XCTAssertNil(ConversationFinds.query(""))
        XCTAssertNil(ConversationFinds.query("a"))
        XCTAssertNil(ConversationFinds.query("  a  "))
        XCTAssertNil(ConversationFinds.query("😀"), "one character, however many code units it takes")
        XCTAssertEqual(ConversationFinds.query("ab"), "ab")
        XCTAssertEqual(ConversationFinds.query("好的"), "好的")
        XCTAssertEqual(ConversationFinds.query("😀😀"), "😀😀")
        XCTAssertEqual(ConversationFinds.query(" two words "), "two words", "the space a keyboard puts after a word is not looked for")
    }

    func testAsciiLettersMatchWhateverTheirCaseAndEverythingElseAsWritten() {
        XCTAssertTrue(ConversationFinds.says("Run the Gradle build", "gradle"))
        XCTAssertTrue(ConversationFinds.says("run the gradle build", "GRADLE B"))
        XCTAssertTrue(ConversationFinds.says("部署到 Staging 环境", "staging 环境"))
        XCTAssertTrue(ConversationFinds.says("abc", "abc"))
        XCTAssertTrue(ConversationFinds.says("xxabc", "abc"))
        XCTAssertFalse(ConversationFinds.says("ab", "abc"))
        XCTAssertFalse(ConversationFinds.says("", "ab"))
        XCTAssertFalse(ConversationFinds.says("gradel", "gradle"))
        // Only ASCII letters are folded: an accented or a full-width letter is itself, and so is punctuation that sits 32 below a letter.
        XCTAssertFalse(ConversationFinds.says("ÉCOLE", "école"))
        XCTAssertTrue(ConversationFinds.says("École", "École"))
        XCTAssertFalse(ConversationFinds.says("ＡＢＣ", "ａｂｃ"))
        XCTAssertFalse(ConversationFinds.says("a[0]", "a{0}"))
        XCTAssertFalse(ConversationFinds.says("@home", "`home"))
    }

    func testOnlyWhatWasAskedAndAnsweredIsLookedThroughInTheOrderOfTheTranscript() {
        let first = asked(turn: "t1", text: "Where is the needle?")
        let command = ran(turn: "t1", command: "grep needle src", output: "src/a.kt: needle")
        let thinking = thought(turn: "t1", text: "The needle must be in src")
        let answer = said(turn: "t1", text: "The Needle is in src/a.kt")
        let second = asked(turn: "t2", text: "nothing of the sort")
        let other = said(turn: "t2", text: "No NEEDLE here")
        XCTAssertTrue(ConversationFinds.searched(first)); XCTAssertTrue(ConversationFinds.searched(answer))
        XCTAssertFalse(ConversationFinds.searched(command)); XCTAssertFalse(ConversationFinds.searched(thinking))
        // A fold holds its command and reasoning; what was asked and its answer keep rows of their own.
        let rows = [row(first), FindRow(id: "fold", items: [command, thinking], folded: true), row(answer), row(second), row(other)]
        let found = ConversationFinds.matches(rows: rows, query: "needle")
        XCTAssertEqual(found.map(\.item), [first.id, answer.id, other.id])
        XCTAssertEqual(found.map(\.item), found.map(\.row), "each is shown by a row of its own")
        XCTAssertTrue(ConversationFinds.matches(rows: rows, query: "grep").isEmpty)
        XCTAssertTrue(ConversationFinds.matches(rows: [], query: "needle").isEmpty)
    }

    func testAMessageInsideAFoldIsAtTheFoldUntilItIsOpenedAndThenAtItsOwnRow() {
        let first = asked(turn: "t1", text: "find the needle")
        let note = said(turn: "t1", text: "Looking for the needle", id: "n", commentary: true)
        let command = ran(turn: "t1", command: "grep needle")
        let answer = said(turn: "t1", text: "The needle is found")
        let fold = "process:t1"
        // Folded: the fold holds its messages as well as the rows it opens into.
        let closed = [row(first), FindRow(id: fold, items: [note, command], folded: true), row(answer)]
        XCTAssertEqual(ConversationFinds.matches(rows: closed, query: "needle"), [match(first), match(note, row: fold), match(answer)])
        XCTAssertEqual(ConversationFinds.row(rows: closed, item: note.id), fold)
        // Opened: the fold still holds its messages; the row inside it is where the message is, in the same place of the order.
        let opened = [row(first), FindRow(id: fold, items: [note, command], folded: true), row(note), row(command), row(answer)]
        XCTAssertEqual(ConversationFinds.matches(rows: opened, query: "needle"), [match(first), match(note), match(answer)])
        XCTAssertEqual(ConversationFinds.row(rows: opened, item: note.id), note.id)
        XCTAssertEqual(ConversationFinds.row(rows: opened, item: answer.id), answer.id)
        // A command is no message, but it has a row all the same: a search may name one.
        XCTAssertEqual(ConversationFinds.row(rows: closed, item: command.id), fold)
        XCTAssertNil(ConversationFinds.row(rows: closed, item: "[\"t9\",\"a\"]"))
    }

    private let keys = ["history-control", "r0", "r1", "r2", "r3", "r4", "timeline-end"]
    private let a = FindMatch(item: "a", row: "r0")
    private let b = FindMatch(item: "b", row: "r2")
    private let c = FindMatch(item: "c", row: "r2")
    private let d = FindMatch(item: "d", row: "r4")

    func testAFindBeginsAtTheMatchAtOrAfterWhatIsOnScreenElseAtTheLastOne() {
        let all = [a, b, c, d]
        XCTAssertEqual(ConversationFinds.nearest(matches: [], keys: keys, first: 0), -1)
        XCTAssertEqual(ConversationFinds.nearest(matches: all, keys: keys, first: 0), 0)
        XCTAssertEqual(ConversationFinds.nearest(matches: all, keys: keys, first: 1), 0, "the row on screen is itself a match")
        XCTAssertEqual(ConversationFinds.nearest(matches: all, keys: keys, first: 2), 1)
        XCTAssertEqual(ConversationFinds.nearest(matches: all, keys: keys, first: 3), 1, "of two in one row, the first")
        XCTAssertEqual(ConversationFinds.nearest(matches: all, keys: keys, first: 4), 3)
        XCTAssertEqual(ConversationFinds.nearest(matches: all, keys: keys, first: 5), 3)
        XCTAssertEqual(ConversationFinds.nearest(matches: all, keys: keys, first: 6), 3, "nothing further down: the nearest above")
        XCTAssertEqual(ConversationFinds.nearest(matches: [a, b], keys: keys, first: 6), 1)
        // A row the list does not hold yet is not a place to begin at.
        XCTAssertEqual(ConversationFinds.nearest(matches: [FindMatch(item: "x", row: "not-there"), d], keys: keys, first: 0), 1)
    }

    func testOtherWordsBeginAtTheNearestMatchAndTheSameWordsKeepTheMessageTheReaderIsAt() {
        var asked = 0
        func near(_ at: Int) -> () -> Int { { asked += 1; return at } }
        let begun = ConversationFinds.found(old: FindResult(), query: "ne", matches: [a, b, d], nearest: near(1))
        XCTAssertEqual(begun, FindResult(query: "ne", matches: [a, b, d], current: 1))
        XCTAssertEqual(begun.match, b)
        // An older page was read: the list grew above, and the reader is still at the same message.
        let grown = ConversationFinds.found(old: begun, query: "ne", matches: [FindMatch(item: "o1", row: "p0"), FindMatch(item: "o2", row: "p1"), a, b, d], nearest: near(0))
        XCTAssertEqual(grown.current, 3); XCTAssertEqual(grown.match, b)
        // A fold was opened: the message has another row and is the same message.
        let moved = ConversationFinds.found(old: grown, query: "ne", matches: [a, FindMatch(item: "b", row: "inside"), d], nearest: near(0))
        XCTAssertEqual(moved.current, 1)
        XCTAssertEqual(asked, 1, "where the reader is was never asked for")
        // The message is gone (taken back, edited): the nearest takes its place.
        XCTAssertEqual(ConversationFinds.found(old: moved, query: "ne", matches: [a, d], nearest: near(1)).current, 1)
        // Other words begin anew, even where the same message says them too.
        XCTAssertEqual(ConversationFinds.found(old: moved, query: "nee", matches: [a, b], nearest: near(0)).current, 0)
        // Nothing found, then something: it begins at the nearest; and a nearest out of range is held to the list.
        let none = ConversationFinds.found(old: moved, query: "zz", matches: [], nearest: near(0))
        XCTAssertEqual(none, FindResult(query: "zz", matches: [], current: -1))
        XCTAssertNil(none.match)
        XCTAssertEqual(ConversationFinds.found(old: none, query: "zz", matches: [a, b], nearest: near(7)).current, 1)
        XCTAssertEqual(ConversationFinds.found(old: none, query: "zz", matches: [a, b], nearest: near(-1)).current, 0)
    }

    func testTheTranscriptMovesForOtherWordsAndForWhatTheReaderAskedForNotForWhatChangesByItself() {
        let at = FindResult(query: "ne", matches: [a, b], current: 1)
        XCTAssertTrue(ConversationFinds.moves(old: FindResult(), next: at, asked: false), "other words")
        XCTAssertTrue(ConversationFinds.moves(old: at, next: FindResult(query: "nee", matches: [a, b], current: 1), asked: false))
        XCTAssertFalse(ConversationFinds.moves(old: at, next: FindResult(query: "ne", matches: [a, b, d], current: 1), asked: false),
                       "the same words and the same message: a reply being written, a page read")
        XCTAssertFalse(ConversationFinds.moves(old: at, next: FindResult(query: "ne", matches: [FindMatch(item: "o", row: "p"), a, b], current: 2), asked: true))
        // A reply that comes to say the words while the reader watches does not take them anywhere.
        XCTAssertFalse(ConversationFinds.moves(old: FindResult(query: "zz"), next: FindResult(query: "zz", matches: [d], current: 0), asked: false))
        // The reader asked to look further back, and there it was.
        XCTAssertTrue(ConversationFinds.moves(old: FindResult(query: "zz"), next: FindResult(query: "zz", matches: [a], current: 0), asked: true))
        XCTAssertFalse(ConversationFinds.moves(old: FindResult(), next: FindResult(query: "zz"), asked: true), "nothing to go to")
    }

    func testNextAndPreviousComeRoundAtTheEnds() {
        let three = FindResult(query: "ne", matches: [a, b, d], current: 0)
        XCTAssertEqual(ConversationFinds.step(three, forward: true).current, 1)
        XCTAssertEqual(ConversationFinds.step(FindResult(query: "ne", matches: [a, b, d], current: 1), forward: true).current, 2)
        XCTAssertEqual(ConversationFinds.step(FindResult(query: "ne", matches: [a, b, d], current: 2), forward: true).current, 0, "past the last is the first")
        XCTAssertEqual(ConversationFinds.step(three, forward: false).current, 2, "before the first is the last")
        XCTAssertEqual(ConversationFinds.step(FindResult(query: "ne", matches: [a, b, d], current: 1), forward: false).current, 0)
        XCTAssertEqual(ConversationFinds.step(FindResult(query: "ne", matches: [a, b, d], current: -1), forward: true).current, 0)
        XCTAssertEqual(ConversationFinds.step(FindResult(query: "ne", matches: [a, b, d], current: -1), forward: false).current, 2)
        let one = FindResult(query: "ne", matches: [a], current: 0)
        XCTAssertEqual(ConversationFinds.step(one, forward: true), one); XCTAssertEqual(ConversationFinds.step(one, forward: false), one)
        XCTAssertEqual(ConversationFinds.step(FindResult(query: "zz"), forward: true), FindResult(query: "zz"))
        XCTAssertEqual(ConversationFinds.step(three, forward: true), FindResult(query: "ne", matches: [a, b, d], current: 1), "the words and the matches stay")
    }

    func testLookingFurtherBackIsOfferedWhileThereIsMoreAndItsEndIsSaidOnlyToAReaderWhoAsked() {
        XCTAssertEqual(ConversationFinds.older(more: true, reading: false, exhausted: false, asked: false), .offered)
        XCTAssertEqual(ConversationFinds.older(more: true, reading: false, exhausted: false, asked: true), .offered)
        XCTAssertEqual(ConversationFinds.older(more: true, reading: true, exhausted: false, asked: true), .reading)
        XCTAssertEqual(ConversationFinds.older(more: true, reading: true, exhausted: false, asked: false), .offered,
                       "a page the conversation reads for its own reasons is not this find's")
        XCTAssertEqual(ConversationFinds.older(more: false, reading: false, exhausted: true, asked: true), .exhausted)
        XCTAssertEqual(ConversationFinds.older(more: false, reading: false, exhausted: true, asked: false), .none)
        XCTAssertEqual(ConversationFinds.older(more: false, reading: false, exhausted: false, asked: true), .none, "offline, or a conversation that cannot be paged")
    }
}
