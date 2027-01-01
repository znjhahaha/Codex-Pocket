import Foundation

/// A message of the open conversation that says what is looked for: its own key, and the row of the transcript that shows it.
public struct FindMatch: Equatable, Hashable, Sendable {
    public var item: String
    public var row: String
    public init(item: String, row: String) { self.item = item; self.row = row }
}

/// A find in the open conversation: the words looked for, the messages that say them in the transcript's order, and
/// the one the reader is at (`current`, -1 where there is none).
public struct FindResult: Equatable, Sendable {
    public var query: String
    public var matches: [FindMatch]
    public var current: Int
    public init(query: String = "", matches: [FindMatch] = [], current: Int = -1) {
        self.query = query; self.matches = matches; self.current = current
    }
    public var match: FindMatch? { matches.indices.contains(current) ? matches[current] : nil }
}

/// What a find says of the pages the phone has not read: nothing, that it can look further back, that it is doing so, or that there is no further.
public enum FindOlder: Equatable, Sendable { case none, offered, reading, exhausted }

/// A row of the transcript as the find sees it: what it holds, and whether it is a fold that opens into rows of its own.
/// `ConversationRow` maps to it as `FindRow(id: row.id, items: row.items, folded: row.processID != nil)`.
public struct FindRow: Equatable, Sendable {
    public var id: String
    public var items: [TimelineItem]
    public var folded: Bool
    public init(id: String, items: [TimelineItem], folded: Bool = false) {
        self.id = id; self.items = items; self.folded = folded
    }
}

public enum ConversationFinds {
    /// Fewer characters than this are not looked for, as on the computer's own search.
    public static let minimumCharacters = 2
    /// Typing is waited out this long before the conversation is read through.
    public static let debounceMilliseconds = 150

    /// What is looked for in `text` as typed, or nil while it is too short. A keyboard's space after a word is not part of it.
    public static func query(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.unicodeScalars.count >= minimumCharacters ? trimmed : nil
    }

    private static func fold(_ scalar: Unicode.Scalar) -> UInt32 {
        let value = scalar.value
        return value >= 65 && value <= 90 ? value + 32 : value
    }

    /// Whether `text` says `words`. ASCII letters are the same whatever their case; everything else is as written.
    public static func says(_ text: String, _ words: String) -> Bool {
        if words.isEmpty { return true }
        let haystack = Array(text.unicodeScalars), needle = Array(words.unicodeScalars)
        guard needle.count <= haystack.count else { return false }
        let first = fold(needle[0])
        for start in 0...(haystack.count - needle.count) {
            if fold(haystack[start]) != first { continue }
            var at = 1
            while at < needle.count && fold(haystack[start + at]) == fold(needle[at]) { at += 1 }
            if at == needle.count { return true }
        }
        return false
    }

    /// What the computer's search reads too: what was asked and what was answered, not what tools put out nor reasoning.
    public static func searched(_ item: TimelineItem) -> Bool {
        item.kind == "userMessage" || item.kind == "agentMessage"
    }

    /// The messages among `rows` that say `query`, each once, in the transcript's order. A fold holds its messages as
    /// well as the rows it opens into; where both hold one, the row inside the fold is its place.
    public static func matches(rows: [FindRow], query: String) -> [FindMatch] {
        var found: [String: FindMatch] = [:], order: [String] = [], folded = Set<String>()
        for row in rows {
            for item in row.items where searched(item) {
                let key = item.id
                if found[key] != nil {
                    if !row.folded, folded.remove(key) != nil { found[key] = FindMatch(item: key, row: row.id) }
                } else if says(item.text, query) {
                    found[key] = FindMatch(item: key, row: row.id)
                    order.append(key)
                    if row.folded { folded.insert(key) }
                }
            }
        }
        return order.compactMap { found[$0] }
    }

    /// The row that shows `item`: one inside an opened fold rather than the fold, which holds the item as well.
    public static func row(rows: [FindRow], item: String) -> String? {
        var fold: String? = nil
        for row in rows where row.items.contains(where: { $0.id == item }) {
            if !row.folded { return row.id }
            if fold == nil { fold = row.id }
        }
        return fold
    }

    /// The match to begin at: the first whose row is at or after `first`, the place in `keys` of the first row on
    /// screen; with none there, the last, which is then the nearest above. -1 where there are no matches.
    public static func nearest(matches: [FindMatch], keys: [String], first: Int) -> Int {
        if matches.isEmpty { return -1 }
        var places: [String: Int] = [:]; places.reserveCapacity(keys.count * 2)
        for (index, key) in keys.enumerated() { places[key] = index }
        for (index, match) in matches.enumerated() where (places[match.row] ?? -1) >= first { return index }
        return matches.count - 1
    }

    /// `old` once the conversation has been read through for `query`. The same words keep the message the reader is at,
    /// wherever it now stands among the matches; other words, and a message that is no longer there, begin at
    /// `nearest`, which is asked for only then.
    public static func found(old: FindResult, query: String, matches: [FindMatch], nearest: () -> Int) -> FindResult {
        if query == old.query, let at = old.match, let index = matches.firstIndex(where: { $0.item == at.item }) {
            return FindResult(query: query, matches: matches, current: index)
        }
        if matches.isEmpty { return FindResult(query: query, matches: matches, current: -1) }
        return FindResult(query: query, matches: matches, current: min(max(nearest(), 0), matches.count - 1))
    }

    /// Whether the transcript goes to the match of `next`. It does for other words and for a message found because the
    /// reader `asked` to look further back; what changes by itself under the same words (a reply being written, a
    /// page read) moves nothing.
    public static func moves(old: FindResult, next: FindResult, asked: Bool) -> Bool {
        guard let match = next.match else { return false }
        return next.query != old.query || (asked && match.item != old.match?.item)
    }

    /// The match after the current one, or before it; past either end it comes round to the other.
    public static func step(_ result: FindResult, forward: Bool) -> FindResult {
        let size = result.matches.count
        if size == 0 { return result }
        var next = result
        if !(0..<size).contains(result.current) { next.current = forward ? 0 : size - 1 }
        else { next.current = (result.current + (forward ? 1 : size - 1)) % size }
        return next
    }

    /// What is said of older pages. `more` is that the phone can read one; reading and the end are only said to a
    /// reader who `asked` for more, since a conversation reads older pages for other reasons too.
    public static func older(more: Bool, reading: Bool, exhausted: Bool, asked: Bool) -> FindOlder {
        if reading && asked { return .reading }
        if exhausted { return asked ? .exhausted : .none }
        if more { return .offered }
        return .none
    }
}
