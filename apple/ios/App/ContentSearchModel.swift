import Foundation
import PocketCore

/// Where a search asks: the paired computer's connection, or a test's stand-in for it. Used on the main actor only.
struct ContentSearchSource {
    let available: @MainActor () -> Bool
    let computer: @MainActor () -> String
    let request: @MainActor (JSON) async throws -> JSON

    init(available: @escaping @MainActor () -> Bool, computer: @escaping @MainActor () -> String, request: @escaping @MainActor (JSON) async throws -> JSON) {
        self.available = available; self.computer = computer; self.request = request
    }
}

extension ContentSearchSource {
    /// What was said in conversations is asked of a computer that is online and advertises `threads.search.v1`.
    @MainActor init(model: PocketModel) {
        self.init(available: { model.online && model.capabilities.contains(ContentSearch.capability) },
                  computer: { model.computer?.id ?? "" },
                  request: { params in try await model.read("threads/search", params, timeout: 20_000) })
    }
}

/// Asks the computer what was said, as the home search field changes (ContentSearch.kt).
///
/// Typing is waited out for `ContentSearch.debounceMilliseconds`; a new query takes the place of the one before it,
/// whose answer is then dropped. A request already sent is never cancelled: the computer ends the older search itself
/// when the newer one arrives, and nothing is asked of a computer that does not advertise `threads.search.v1`.
/// The computer stops reading when its time for one request is up, so it is asked to go on by itself,
/// `ContentSearch.rounds` requests in all, before the reader has to ask. What it finds is shown as it comes.
@MainActor
final class ContentSearchModel: ObservableObject {
    @Published private(set) var state = ContentSearchState()
    private let pause: @MainActor (Int64) async -> Void
    private var generation: UInt64 = 0
    private var cursor: JSON?
    private var failed = false
    /// The computer the matches shown were found on: another computer's matches are not this one's.
    private var searchedComputer = ""

    init(pause: @escaping @MainActor (Int64) async -> Void = { millis in try? await Task.sleep(for: .milliseconds(millis)) }) {
        self.pause = pause
    }

    /// Looks for `text` in what was said in the conversations of `model`, or puts the search away while there is
    /// nothing to look for or no computer that can search.
    func search(text: String, archived: Bool, model: PocketModel) {
        search(text: text, archived: archived, source: ContentSearchSource(model: model))
    }

    /// Goes on from where the computer stopped, or to its next page.
    func more(model: PocketModel) {
        more(source: ContentSearchSource(model: model))
    }

    /// Looks for `text` through `source`. Words already answered for, or still being looked for, are not asked again.
    func search(text: String, archived: Bool, source: ContentSearchSource) {
        guard let query = ContentSearch.query(text), source.available() else { clear(); return }
        let shown = state
        let computer = source.computer()
        let sameComputer = searchedComputer == computer
        if shown.query == query && shown.archived == archived && sameComputer && !failed { return }
        let round = start()
        searchedComputer = computer
        var next = shown
        next.query = query
        next.archived = archived
        // What was found in the other list, or on another computer, is not this one's.
        next.matches = shown.archived == archived && sameComputer ? shown.matches : []
        next.loading = true
        next.truncated = false
        next.more = false
        state = next
        let pause = self.pause
        Task { @MainActor [weak self] in
            await pause(ContentSearch.debounceMilliseconds)
            guard let self, round == self.generation else { return }
            await self.read(round: round, query: query, archived: archived, from: nil, source: source)
        }
    }

    /// Goes on through `source` from where the computer stopped, or to its next page. Going on is not typing: it is
    /// asked at once.
    func more(source: ContentSearchSource) {
        let shown = state
        guard shown.more, !shown.loading, let from = cursor, source.available() else { return }
        let round = start()
        cursor = from
        var next = shown
        next.loading = true
        state = next
        Task { @MainActor [weak self] in
            guard let self, round == self.generation else { return }
            await self.read(round: round, query: shown.query, archived: shown.archived, from: from, source: source)
        }
    }

    /// Puts away what was found and lets go of any answer still on its way: a later one is not taken.
    func clear() {
        _ = start()
        searchedComputer = ""
        state = ContentSearchState()
    }

    private func start() -> UInt64 {
        cursor = nil
        failed = false
        generation &+= 1
        return generation
    }

    private func read(round: UInt64, query: String, archived: Bool, from: JSON?, source: ContentSearchSource) async {
        let computerID = source.computer()
        var at = from
        for asked in 0..<ContentSearch.rounds {
            var params: JSON = ["query": .string(query), "archived": .bool(archived), "limit": .integer(Int64(ContentSearch.limit))]
            if let at { params["cursor"] = at }
            let reply: JSON
            do {
                reply = try await source.request(params)
            } catch is CancellationError {
                return
            } catch {
                // The answer to words since replaced is not taken, not even its failure.
                guard round == generation else { return }
                failed = true
                cursor = at
                state.loading = false
                return
            }
            // An answer to words since replaced, or from another computer than the one now paired, is dropped.
            guard round == generation, source.computer() == computerID else { return }
            let found = contentMatches(reply: reply, computerID: computerID)
            let nextCursor = reply["nextCursor"]
            cursor = nextCursor.isNull ? nil : nextCursor
            let truncated = reply["truncated"].bool
            let goesOn = truncated && cursor != nil && asked < ContentSearch.rounds - 1
            var updated = state
            updated.matches = at == nil ? found : mergeContentMatches(shown: updated.matches, next: found)
            updated.loading = goesOn
            updated.truncated = truncated
            updated.more = cursor != nil
            state = updated
            guard goesOn else { return }
            at = cursor
        }
    }
}

/// Holds the message a search found in a conversation until the conversation's page takes it up (Android's
/// `conversationJump` flow): the home list asks for a jump as it opens the conversation, and the page lets it go.
@MainActor
final class ConversationJumpStore: ObservableObject {
    @Published var pending: ConversationJump?
    private var serial: Int64 = 0

    /// Holds `jump` for the conversation it names, told apart from any earlier one by its serial.
    func request(_ jump: ConversationJump) {
        pending = jump
    }

    /// A new jump to the message a search found, counted so the same message asked for again is told apart.
    @discardableResult
    func request(key: ThreadKey, role: String, query: String, turnID: String?, itemID: String?) -> ConversationJump {
        serial &+= 1
        let jump = ConversationJump(key: key, role: role, query: query, turnID: turnID, itemID: itemID, serial: serial)
        pending = jump
        return jump
    }

    /// Lets go of `jump` once the page has taken it up; a later jump is not let go of by an earlier one's page.
    func consume(_ jump: ConversationJump) {
        if pending == jump { pending = nil }
    }
}
