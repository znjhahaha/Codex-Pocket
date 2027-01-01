import XCTest
import SwiftUI
import PocketCore
@testable import CodexPocket

/// A stand-in for the paired computer: records what is asked and answers when the test says so.
@MainActor
private final class Wire {
    var online = true
    var computer = "pc"
    private(set) var asked: [JSON] = []
    private var waiting: [(params: JSON, resume: (Result<JSON, Error>) -> Void)] = []

    var pending: Int { waiting.count }

    func source() -> ContentSearchSource {
        ContentSearchSource(available: { self.online }, computer: { self.computer }, request: { params in
            self.asked.append(params)
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSON, Error>) in
                self.waiting.append((params, { result in continuation.resume(with: result) }))
            }
        })
    }

    func reply(_ value: JSON) {
        guard !waiting.isEmpty else { XCTFail("nothing was asked"); return }
        waiting.removeFirst().resume(.success(value))
    }

    func fail() {
        guard !waiting.isEmpty else { XCTFail("nothing was asked"); return }
        waiting.removeFirst().resume(.failure(PocketError.unavailable("连不上")))
    }
}

/// The home search over what was said: what is asked of the computer, when, and what is taken of its answers.
final class ContentSearchModelTests: XCTestCase {
    private func hitJSON(_ text: String, start: Int = 0, end: Int? = nil, item: String? = nil, turn: String? = nil, role: String = "user") -> JSON {
        var value: JSON = ["snippet": .string(text), "start": .integer(Int64(start)), "end": .integer(Int64(end ?? text.utf16.count)), "role": .string(role), "at": 0]
        if let item { value["itemId"] = .string(item) }
        if let turn { value["turnId"] = .string(turn) }
        return value
    }

    private func row(_ id: String, name: String, cwd: String = "/work/app", hits: [JSON]) -> JSON {
        ["id": .string(id), "configStoreId": "store", "runtimeId": "history:store", "source": "desktop", "name": .string(name),
         "cwd": .string(cwd), "updatedAt": 1_700_000_000_000, "archived": false, "hits": .array(hits), "hitCount": .integer(Int64(hits.count))]
    }

    private func answer(_ rows: [JSON], cursor: JSON = .null, truncated: Bool = false) -> JSON {
        ["data": .array(rows), "nextCursor": cursor, "truncated": .bool(truncated)]
    }

    @MainActor
    private func settle(file: StaticString = #filePath, line: UInt = #line, until condition: @MainActor () -> Bool) async {
        for _ in 0..<500 {
            if condition() { return }
            await Task.yield()
        }
        XCTAssertTrue(condition(), "condition was not reached", file: file, line: line)
    }

    @MainActor
    private func quiesce() async {
        for _ in 0..<20 { await Task.yield() }
    }

    @MainActor func testTypingIsWaitedOutAndOnlyTheLastWordsAreAsked() async {
        let wire = Wire(), model = ContentSearchModel(pause: { _ in }), source = wire.source()
        model.search(text: "he", archived: false, source: source)
        model.search(text: "hel", archived: false, source: source)
        model.search(text: "hello", archived: false, source: source)
        await settle { wire.pending == 1 }
        XCTAssertEqual(wire.asked.map { $0["query"].string }, ["hello"])
        XCTAssertEqual(wire.asked.first?["archived"], .bool(false))
        XCTAssertEqual(wire.asked.first?["limit"], .integer(Int64(ContentSearch.limit)))
        XCTAssertEqual(model.state.query, "hello")
        XCTAssertTrue(model.state.loading)
    }

    @MainActor func testTheSameWordsAreNotAskedAgainAndWhatIsFoundStays() async {
        let wire = Wire(), model = ContentSearchModel(pause: { _ in }), source = wire.source()
        model.search(text: "hello", archived: false, source: source)
        await settle { wire.pending == 1 }
        wire.reply(answer([row("t1", name: "Hello", hits: [hitJSON("hello there")])]))
        await settle { !model.state.loading }
        XCTAssertEqual(model.state.matches.map(\.title), ["Hello"])
        model.search(text: " hello ", archived: false, source: source)
        await quiesce()
        XCTAssertEqual(wire.asked.count, 1)
        XCTAssertEqual(model.state.matches.map(\.title), ["Hello"])
    }

    @MainActor func testNothingIsAskedForWordsTooShortOrTooLongOrAComputerThatCannotSearch() async {
        let wire = Wire(), model = ContentSearchModel(pause: { _ in }), source = wire.source()
        model.search(text: " hello", archived: false, source: source)
        await settle { wire.pending == 1 }
        wire.reply(answer([row("t1", name: "Hello", hits: [hitJSON("hello")])]))
        await settle { !model.state.loading }
        // Words that no longer qualify put the group away, and the answer still on its way is not taken.
        model.search(text: " h ", archived: false, source: source)
        XCTAssertEqual(model.state, ContentSearchState())
        model.search(text: "hello", archived: false, source: source)
        await settle { wire.pending == 1 }
        model.search(text: String(repeating: "a", count: ContentSearch.maximumCharacters + 1), archived: false, source: source)
        XCTAssertEqual(model.state, ContentSearchState())
        wire.reply(answer([row("t1", name: "Late", hits: [hitJSON("hello")])]))
        await quiesce()
        XCTAssertEqual(model.state, ContentSearchState())
        // A computer that does not advertise the search is not asked.
        let asked = wire.asked.count
        wire.online = false
        model.search(text: "hello", archived: false, source: source)
        await quiesce()
        XCTAssertEqual(wire.asked.count, asked)
        XCTAssertEqual(model.state, ContentSearchState())
    }

    @MainActor func testAnAnswerToWordsSinceReplacedIsDropped() async {
        let wire = Wire(), model = ContentSearchModel(pause: { _ in }), source = wire.source()
        model.search(text: "hello", archived: false, source: source)
        await settle { wire.pending == 1 }
        model.search(text: "world", archived: false, source: source)
        await settle { wire.pending == 2 }
        wire.reply(answer([row("t1", name: "Hello", hits: [hitJSON("hello world")])]))
        await quiesce()
        XCTAssertEqual(model.state.query, "world")
        XCTAssertTrue(model.state.matches.isEmpty)
        XCTAssertTrue(model.state.loading)
        wire.reply(answer([row("t2", name: "World", hits: [hitJSON("world")])]))
        await settle { !model.state.loading }
        XCTAssertEqual(model.state.matches.map(\.title), ["World"])
    }

    @MainActor func testWordsAskedOfAnotherComputerAreAskedAgainAndTheOldRowsGo() async {
        let wire = Wire(), model = ContentSearchModel(pause: { _ in }), source = wire.source()
        model.search(text: "hello", archived: false, source: source)
        await settle { wire.pending == 1 }
        wire.reply(answer([row("t1", name: "Hello", hits: [hitJSON("hello")])]))
        await settle { !model.state.loading }
        XCTAssertEqual(model.state.matches.count, 1)
        wire.computer = "other"
        model.search(text: "hello", archived: false, source: source)
        await settle { wire.pending == 1 }
        XCTAssertEqual(wire.asked.count, 2)
        XCTAssertTrue(model.state.matches.isEmpty)
        XCTAssertTrue(model.state.loading)
        wire.reply(answer([row("t2", name: "Elsewhere", hits: [hitJSON("hello")])]))
        await settle { !model.state.loading }
        XCTAssertEqual(model.state.matches.map(\.title), ["Elsewhere"])
        XCTAssertEqual(model.state.matches.first?.key.computer, "other")
    }

    @MainActor func testAnAnswerFromAnotherComputerIsDropped() async {
        let wire = Wire(), model = ContentSearchModel(pause: { _ in }), source = wire.source()
        model.search(text: "hello", archived: false, source: source)
        await settle { wire.pending == 1 }
        wire.computer = "other"
        wire.reply(answer([row("t1", name: "Hello", hits: [hitJSON("hello")])]))
        await quiesce()
        XCTAssertTrue(model.state.matches.isEmpty)
    }

    @MainActor func testAFailureIsAskedAgainWithTheSameWords() async {
        let wire = Wire(), model = ContentSearchModel(pause: { _ in }), source = wire.source()
        model.search(text: "hello", archived: false, source: source)
        await settle { wire.pending == 1 }
        wire.fail()
        await settle { !model.state.loading }
        XCTAssertTrue(model.state.matches.isEmpty)
        model.search(text: "hello", archived: false, source: source)
        await settle { wire.pending == 1 }
        XCTAssertEqual(wire.asked.count, 2)
    }

    @MainActor func testAComputerThatKeepsStoppingIsAskedToGoOnByItselfAndItsPartsAreMerged() async {
        let wire = Wire(), model = ContentSearchModel(pause: { _ in }), source = wire.source()
        model.search(text: "hello", archived: false, source: source)
        for round in 0..<ContentSearch.rounds {
            await settle { wire.pending == 1 }
            let n = round + 1
            wire.reply(answer([row("t1", name: "Hello", hits: [hitJSON("hello \(n)", item: "i\(n)", turn: "u\(n)")])],
                              cursor: .string("c\(n)"), truncated: true))
        }
        await settle { !model.state.loading }
        XCTAssertEqual(wire.asked.count, ContentSearch.rounds)
        for round in 1..<ContentSearch.rounds { XCTAssertEqual(wire.asked[round]["cursor"], .string("c\(round)")) }
        XCTAssertTrue(model.state.more)
        XCTAssertTrue(model.state.truncated)
        let match = model.state.matches.first
        XCTAssertEqual(model.state.matches.count, 1)
        XCTAssertEqual(match?.hits.map(\.itemID), ["i1", "i2", "i3"])
        XCTAssertEqual(match?.hitCount, 4)
    }

    @MainActor func testMoreAsksFromWhereTheComputerStoppedAndMerges() async {
        let wire = Wire(), model = ContentSearchModel(pause: { _ in }), source = wire.source()
        model.search(text: "hello", archived: false, source: source)
        await settle { wire.pending == 1 }
        wire.reply(answer([row("t1", name: "Hello", hits: [hitJSON("hello", item: "i1", turn: "u1")])], cursor: "c1"))
        await settle { !model.state.loading }
        XCTAssertTrue(model.state.more)
        XCTAssertFalse(model.state.truncated)
        XCTAssertNil(wire.asked[0]["cursor"].optionalString)
        model.more(source: source)
        await settle { wire.pending == 1 }
        XCTAssertEqual(wire.asked.count, 2)
        XCTAssertEqual(wire.asked[1]["cursor"], .string("c1"))
        wire.reply(answer([row("t1", name: "Hello", hits: [hitJSON("hello", item: "i1", turn: "u1"), hitJSON("hello again", item: "i2", turn: "u2")])], cursor: "c2"))
        await settle { !model.state.loading }
        XCTAssertEqual(model.state.matches.count, 1)
        XCTAssertEqual(model.state.matches.first?.hits.map(\.itemID), ["i1", "i2"])
        XCTAssertTrue(model.state.more)
        XCTAssertEqual(model.state.matches.first?.hits.map(\.snippet), ["hello", "hello again"])
    }

    @MainActor func testRowsFollowTheListsAndProjectsOfThisPage() {
        let rows = contentMatches(reply: answer([
            row("t1", name: "Hello", hits: [hitJSON("hello")]),
            row("t2", name: "Other", cwd: "/work/other", hits: [hitJSON("hello")])
        ]), computerID: "pc")
        let state = ContentSearchState(query: "hello", archived: false, matches: rows)
        XCTAssertEqual(homeContentMatches(state, search: " hello ", archived: false, computerID: "pc", project: nil).map(\.title), ["Hello", "Other"])
        let project = SessionsProject(Chat(key: ThreadKey(computer: "pc", store: "store", thread: "t2"), runtimeID: "history:store", raw: ["cwd": "/work/other"]))
        XCTAssertEqual(homeContentMatches(state, search: "hello", archived: false, computerID: "pc", project: project).map(\.title), ["Other"])
        XCTAssertTrue(homeContentMatches(state, search: "hello", archived: true, computerID: "pc", project: nil).isEmpty)
        XCTAssertTrue(homeContentMatches(state, search: "hel", archived: false, computerID: "pc", project: nil).isEmpty, "the answer is for other words")
        XCTAssertTrue(homeContentMatches(state, search: "h", archived: false, computerID: "pc", project: nil).isEmpty)
        XCTAssertTrue(homeContentMatches(state, search: "hello", archived: false, computerID: "other", project: nil).isEmpty)
        XCTAssertTrue(homeContentMatches(nil, search: "hello", archived: false, computerID: "pc", project: nil).isEmpty)
    }

    func testTheLinePutsTheProjectFirstAndTheMatchInInk() {
        let ink = Color.red
        let hit = contentHit(["snippet": .string("a😀hello there"), "start": 2, "end": 7, "role": "user"])
        XCTAssertNotNil(hit, "the computer counts characters, here UTF-16 code units")
        guard let hit else { return }
        let line = homeContentLine(project: "app", hit: hit, ink: ink)
        XCTAssertEqual(String(line.characters), "app · a😀hello there")
        let strong = line.runs.filter { $0.foregroundColor == ink }.map { String(line[$0.range].characters) }
        XCTAssertEqual(strong, ["hello"])
        let plain = homeContentLine(project: "  ", hit: ContentHit(role: "assistant", snippet: "short", start: 5, end: 9), ink: ink)
        XCTAssertEqual(String(plain.characters), "short")
        XCTAssertTrue(plain.runs.allSatisfy { $0.foregroundColor != ink })
    }
}
