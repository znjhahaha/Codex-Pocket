import XCTest
@testable import PocketCore

/// How the computer's answers to a search over what was said are read, and where a message found is in what the phone holds.
final class ContentSearchTests: XCTestCase {
    private func hit(_ snippet: String, _ start: Int, _ end: Int, role: String = "assistant", turn: String = "t1", item: String = "i1") -> JSON {
        ["role": .string(role), "snippet": .string(snippet), "start": .integer(Int64(start)), "end": .integer(Int64(end)),
         "turnId": .string(turn), "itemId": .string(item), "at": 7]
    }
    private func row(_ id: String, _ hits: JSON..., store: String = "store", count: Int? = nil) -> JSON {
        var fields: [String: JSON] = ["configStoreId": .string(store), "id": .string(id), "name": .string("Title \(id)"), "cwd": "D:/work",
                                      "updatedAt": 5, "archived": false, "hits": .array(hits)]
        if let count { fields["hitCount"] = .integer(Int64(count)) }
        return .object(fields)
    }
    private func reply(_ rows: JSON..., cursor: String? = nil, truncated: Bool = false) -> JSON {
        .object(["data": .array(rows), "truncated": .bool(truncated), "nextCursor": cursor.map(JSON.string) ?? .null])
    }
    private func slice(_ hit: ContentHit) -> String {
        let start = hit.snippet.utf16.index(hit.snippet.utf16.startIndex, offsetBy: hit.start)
        let end = hit.snippet.utf16.index(hit.snippet.utf16.startIndex, offsetBy: hit.end)
        return String(hit.snippet[start..<end])
    }

    func testWordsAreLookedForFromTwoCharactersOnAndNotTooLong() {
        XCTAssertNil(ContentSearch.query(""))
        XCTAssertNil(ContentSearch.query("n"))
        XCTAssertNil(ContentSearch.query("  n  "))
        XCTAssertNil(ContentSearch.query(String(repeating: "n", count: ContentSearch.maximumCharacters + 1)))
        XCTAssertEqual(ContentSearch.query(" alpha "), "alpha")
        XCTAssertEqual(ContentSearch.query("😀😀"), "😀😀", "two characters are enough, however many code units they take")
        XCTAssertEqual(ContentSearch.maximumCharacters, 200)
        XCTAssertEqual(ContentSearch.minimumCharacters, 2)
    }

    func testAHitsPlaceIsCountedInCharactersByTheComputerAndInCodeUnitsHere() throws {
        // The emoji is one character to the computer and two UTF-16 code units to a Swift string.
        let found = try XCTUnwrap(contentHit(hit("😀 hello world", 2, 7, role: "user")))
        XCTAssertEqual(slice(found), "hello")
        XCTAssertEqual(found.start, 3)
        XCTAssertEqual(found.end, 8)
        XCTAssertEqual(found, ContentHit(role: "user", snippet: "😀 hello world", start: 3, end: 8, turnID: "t1", itemID: "i1", at: 7))
        let whole = try XCTUnwrap(contentHit(hit("答案是 😀😀", 4, 6)))
        XCTAssertEqual(slice(whole), "😀😀")
        // Whoever said it that is not the reader is the assistant; a place past the end is held to the end.
        XCTAssertEqual(contentHit(hit("abc", 0, 1, role: "agent"))?.role, "assistant")
        let clamped = try XCTUnwrap(contentHit(hit("abc", 9, 2)))
        XCTAssertEqual(clamped.start, 3)
        XCTAssertEqual(clamped.end, 3)
        XCTAssertNil(contentHit(hit("", 0, 0)))
        let unnamed = try XCTUnwrap(contentHit(.object(["snippet": "abc", "turnId": " ", "itemId": ""])))
        XCTAssertNil(unnamed.turnID, "a blank turn is no turn")
        XCTAssertNil(unnamed.itemID)
    }

    func testAConversationWithNothingToShowForItIsNoRow() {
        let rows = contentMatches(reply: reply(
            row("a", hit("one", 0, 3, item: "1"), hit("two", 0, 3, item: "2"), hit("three", 0, 5, item: "3"), hit("four", 0, 4, item: "4"), count: 9),
            row("nothing"), row("blank", hit("", 0, 0)), row("", hit("no id", 0, 2)), row("homeless", hit("no store", 0, 2), store: ""),
            row("b", hit("only", 0, 4))), computerID: "pc")
        XCTAssertEqual(rows.map(\.key.thread), ["a", "b"])
        let first = rows[0]
        XCTAssertEqual(first.key, ThreadKey(computer: "pc", store: "store", thread: "a"))
        XCTAssertEqual(first.runtimeID, "history:store")
        XCTAssertEqual(first.source, "desktop")
        XCTAssertEqual(first.title, "Title a")
        XCTAssertEqual(first.cwd, "D:/work")
        XCTAssertEqual(first.hits.map(\.itemID), ["1", "2", "3"], "no more lines are kept than a row can lead to")
        XCTAssertEqual(first.hitCount, 9)
        XCTAssertEqual(first.archived, false)
        XCTAssertEqual(first.updatedAt, 5)
        // A count the computer did not give, or gave too low, is at least what is shown.
        XCTAssertEqual(rows[1].hitCount, 1)
        let low = contentMatches(reply: reply(row("c", hit("x", 0, 1, item: "1"), hit("y", 0, 1, item: "2"), count: 1)), computerID: "pc")
        XCTAssertEqual(low.count, 1)
        XCTAssertEqual(low.first?.hitCount, 2)
        XCTAssertTrue(contentMatches(reply: .object([:]), computerID: "pc").isEmpty)
    }

    func testAMatchFromAnotherAgentSaysWhoseItIsAndOneWithoutAnAgentIsCodexs() {
        var claude = row("c", hit("x", 0, 1))
        claude["agent"] = "claude"
        let rows = contentMatches(reply: reply(claude, row("plain", hit("y", 0, 1))), computerID: "pc")
        XCTAssertEqual(rows.map(\.agent), ["claude", "codex"])
        XCTAssertEqual(rows[1].agent, CodingAgents.codex)
        let merged = mergeContentMatches(shown: [rows[0]], next: [ContentMatch(key: rows[0].key, runtimeID: rows[0].runtimeID, source: rows[0].source, title: rows[0].title,
            cwd: rows[0].cwd, updatedAt: rows[0].updatedAt, archived: false, hits: [ContentHit(role: "assistant", snippet: "z", start: 0, end: 1, turnID: "t2", itemID: "i2")],
            hitCount: 1, agent: "claude")])
        XCTAssertEqual(merged.first?.agent, "claude")
    }

    private func match(_ id: String, _ items: String..., count: Int? = nil) -> ContentMatch {
        ContentMatch(key: ThreadKey(computer: "pc", store: "store", thread: id), runtimeID: "history:store", source: "desktop", title: id, cwd: "",
                     updatedAt: 0, archived: false, hits: items.map { ContentHit(role: "assistant", snippet: $0, start: 0, end: 1, turnID: "t1", itemID: $0) },
                     hitCount: count ?? items.count)
    }

    func testAConversationThatComesAgainKeepsItsOneRow() {
        let merged = mergeContentMatches(shown: [match("a", "1", "2"), match("b", "1")], next: [match("c", "1"), match("a", "2", "3", "4", count: 5)])
        XCTAssertEqual(merged.map(\.key.thread), ["a", "b", "c"], "in the order they were first found")
        XCTAssertEqual(merged[0].hits.map(\.itemID), ["1", "2", "3"], "a line already shown is not shown twice, and no more are kept than before")
        XCTAssertEqual(merged[0].hitCount, 7)
        XCTAssertEqual(merged[1], match("b", "1"))
    }

    private func message(_ turn: String, _ id: String, _ text: String, user: Bool = false) -> TimelineItem {
        var raw: JSON = ["id": .string(id)]
        if user { raw["type"] = "userMessage"; raw["content"] = [["type": "text", "text": .string(text)]] }
        else { raw["type"] = "agentMessage"; raw["text"] = .string(text) }
        return TimelineItem(turnID: turn, raw: raw, complete: true)
    }
    private var held: Timeline {
        var timeline = Timeline()
        timeline.items = [
            message("t1", "u1", "Where is the Needle?", user: true), message("t1", "a1", "The needle is in the hay."),
            message("t2", "u1", "and the needle again", user: true), message("t2", "a1", "Nothing here."), message("t2", "a2", "A NEEDLE, again."),
            TimelineItem(turnID: "t2", raw: ["id": "c1", "type": "commandExecution", "command": "grep needle"], complete: true)
        ]
        return timeline
    }
    private let chat = ThreadKey(computer: "pc", store: "store", thread: "chat")

    func testAMessageFoundIsKnownByItsOwnNameThenByItsTurnAndItsWordsThenByItsWordsAlone() {
        let timeline = held
        func at(_ role: String, _ turn: String? = nil, _ item: String? = nil, query: String = "needle") -> String? {
            ConversationJump(key: chat, role: role, query: query, turnID: turn, itemID: item).find(in: timeline)?.id
        }
        // By name: the words need not even be in it, and the same name in another turn is another message.
        XCTAssertEqual(at("assistant", "t2", "a1"), message("t2", "a1", "").id)
        XCTAssertEqual(at("assistant", "t1", "a1"), message("t1", "a1", "").id)
        XCTAssertEqual(at("assistant", nil, "a1"), message("t1", "a1", "").id)
        XCTAssertEqual(at("user", "t2", "u1"), message("t2", "u1", "").id, "the reader's own message, not the answer of the same name")
        XCTAssertNil(at("assistant", "t2", "c1", query: "nothing of the kind"), "a command is not a message")
        // A runtime that numbers a turn's items otherwise: the last message of that turn that says the words, whatever their case.
        XCTAssertEqual(at("assistant", "t2", "item_7"), message("t2", "a2", "").id)
        XCTAssertEqual(at("assistant", "t1"), message("t1", "a1", "").id)
        XCTAssertEqual(at("user", "t1", "item_0"), message("t1", "u1", "").id)
        XCTAssertNil(at("assistant", "t9", "item_7"))
        XCTAssertNil(at("assistant", nil, "item_7"), "a name alone that is not held says nothing of where")
        // Neither turn nor name: the last message of that side that says the words.
        XCTAssertEqual(at("assistant"), message("t2", "a2", "").id)
        XCTAssertEqual(at("user"), message("t2", "u1", "").id)
        XCTAssertNil(at("assistant", query: "thread"))
    }
}
