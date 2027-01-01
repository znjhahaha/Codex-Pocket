import Foundation

/// A message that says what was searched for: one line around the match, and where the message is.
/// `start` and `end` are offsets into `snippet` in UTF-16 code units, ready for `String` and `NSRange`.
public struct ContentHit: Codable, Hashable, Sendable {
    public var role: String
    public var snippet: String
    public var start: Int
    public var end: Int
    public var turnID: String?
    public var itemID: String?
    public var at: Int64
    public init(role: String, snippet: String, start: Int, end: Int, turnID: String? = nil, itemID: String? = nil, at: Int64 = 0) {
        self.role = role; self.snippet = snippet; self.start = start; self.end = end
        self.turnID = turnID; self.itemID = itemID; self.at = at
    }
}

/// A conversation in which something said matches, as the computer found it.
public struct ContentMatch: Codable, Hashable, Sendable {
    public var key: ThreadKey
    public var runtimeID: String
    public var source: String
    public var title: String
    public var cwd: String
    public var updatedAt: Int64
    public var archived: Bool
    public var hits: [ContentHit]
    public var hitCount: Int
    /// Whose conversation it is: Codex's, or another agent's the computer read from that agent's own record.
    public var agent: String
    public init(key: ThreadKey, runtimeID: String, source: String, title: String, cwd: String, updatedAt: Int64, archived: Bool, hits: [ContentHit], hitCount: Int,
                agent: String = CodingAgents.codex) {
        self.key = key; self.runtimeID = runtimeID; self.source = source; self.title = title; self.cwd = cwd
        self.updatedAt = updatedAt; self.archived = archived; self.hits = hits; self.hitCount = hitCount; self.agent = agent
    }
}

/// What the computer found said in conversations. `query` is what is being looked for; `matches` are of the last
/// answer and stay while the next one is on its way. `truncated` says the computer stopped before it had read
/// everything, `more` that it can go on from where it stopped.
public struct ContentSearchState: Equatable, Sendable {
    public var query: String
    public var archived: Bool
    public var matches: [ContentMatch]
    public var loading: Bool
    public var truncated: Bool
    public var more: Bool
    public init(query: String = "", archived: Bool = false, matches: [ContentMatch] = [], loading: Bool = false, truncated: Bool = false, more: Bool = false) {
        self.query = query; self.archived = archived; self.matches = matches; self.loading = loading; self.truncated = truncated; self.more = more
    }
}

/// Constants of the computer's search over what was said (ContentSearch.kt).
public enum ContentSearch {
    public static let capability = "threads.search.v1"
    public static let debounceMilliseconds: Int64 = 300
    public static let minimumCharacters = 2
    public static let maximumCharacters = 200
    public static let limit = 30
    /// Requests one search, or one "go on", makes of a computer that keeps stopping for its time.
    public static let rounds = 4
    public static let hits = 3

    /// What is looked for in `text` as typed, or nil while it is too short or too long. Spaces around it are not part of it.
    public static func query(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let count = trimmed.unicodeScalars.count
        return count >= minimumCharacters && count <= maximumCharacters ? trimmed : nil
    }
}

private func contentNumber(_ value: JSON) -> Double {
    switch value {
    case .integer(let v): return Double(v)
    case .unsigned(let v): return Double(v)
    case .number(let v): return v.isFinite ? v : 0
    case .string(let v): return Double(v) ?? 0
    default: return 0
    }
}

private func contentInteger(_ value: JSON) -> Int64 {
    switch value {
    case .integer(let v): return v
    case .unsigned(let v): return Int64(clamping: v)
    case .number(let v): return v.isFinite ? Int64(v) : 0
    case .string(let v): return Int64(v) ?? 0
    default: return 0
    }
}

private func contentString(_ value: JSON, _ fallback: String = "") -> String {
    if case .string(let text) = value { return text }
    return fallback
}

private func contentFlag(_ value: JSON, _ fallback: Bool = false) -> Bool {
    switch value {
    case .bool(let flag): return flag
    case .string(let text): return Bool(text) ?? fallback
    default: return fallback
    }
}

private func contentBlank(_ text: String) -> Bool {
    text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

/// Reads one hit of the computer's answer. The computer counts a snippet's characters whole (Unicode code points);
/// a Swift string counts an emoji as two UTF-16 code units, and so are `start` and `end` here. Nil for an empty snippet.
public func contentHit(_ value: JSON) -> ContentHit? {
    let snippet = contentString(value["snippet"])
    if snippet.isEmpty { return nil }
    let points = snippet.unicodeScalars.count
    let rawStart = contentNumber(value["start"])
    let rawEnd = contentNumber(value["end"])
    let startPoints = Int(min(max(rawStart, 0), Double(points)))
    let endPoints = Int(min(max(rawEnd, Double(startPoints)), Double(points)))
    let scalars = snippet.unicodeScalars
    let startIndex = scalars.index(scalars.startIndex, offsetBy: startPoints)
    let endIndex = scalars.index(scalars.startIndex, offsetBy: endPoints)
    let start = snippet.utf16.distance(from: snippet.startIndex, to: startIndex)
    let end = snippet.utf16.distance(from: snippet.startIndex, to: endIndex)
    let turnID = contentString(value["turnId"])
    let itemID = contentString(value["itemId"])
    return ContentHit(role: contentString(value["role"]) == "user" ? "user" : "assistant", snippet: snippet, start: start, end: end,
                      turnID: contentBlank(turnID) ? nil : turnID, itemID: contentBlank(itemID) ? nil : itemID, at: contentInteger(value["at"]))
}

/// The conversations in the computer's answer to `threads/search`, each with at most `ContentSearch.hits` hits.
public func contentMatches(reply: JSON, computerID: String) -> [ContentMatch] {
    reply["data"].array.compactMap { value -> ContentMatch? in
        let store = contentString(value["configStoreId"])
        let id = contentString(value["id"])
        let all = value["hits"].array.compactMap(contentHit)
        if contentBlank(store) || contentBlank(id) || all.isEmpty { return nil }
        let hits = Array(all.prefix(ContentSearch.hits))
        let count = contentInteger(value["hitCount"])
        let hitCount = max(Int64(Int32(clamping: count)), Int64(all.count))
        return ContentMatch(key: ThreadKey(computer: computerID, store: store, thread: id),
                            runtimeID: contentString(value["runtimeId"], "history:\(store)"), source: contentString(value["source"], "desktop"),
                            title: contentString(value["name"]), cwd: contentString(value["cwd"]), updatedAt: contentInteger(value["updatedAt"]),
                            archived: contentFlag(value["archived"]), hits: hits, hitCount: Int(hitCount),
                            agent: contentBlank(contentString(value["agent"])) ? CodingAgents.codex : contentString(value["agent"]))
    }
}

/// A conversation the computer stopped in the middle of comes again when it goes on: one row keeps both parts.
public func mergeContentMatches(shown: [ContentMatch], next: [ContentMatch]) -> [ContentMatch] {
    var rows: [ThreadKey: ContentMatch] = [:]
    var order: [ThreadKey] = []
    for row in shown {
        if rows[row.key] == nil { order.append(row.key) }
        rows[row.key] = row
    }
    for row in next {
        guard let old = rows[row.key] else {
            order.append(row.key); rows[row.key] = row; continue
        }
        let fresh = row.hits.filter { hit in hit.itemID == nil || old.hits.allSatisfy { $0.itemID != hit.itemID || $0.turnID != hit.turnID } }
        let hits = Array((old.hits + fresh).prefix(ContentSearch.hits))
        rows[row.key] = ContentMatch(key: old.key, runtimeID: old.runtimeID, source: old.source, title: old.title, cwd: old.cwd,
                                     updatedAt: old.updatedAt, archived: old.archived, hits: hits, hitCount: old.hitCount + row.hitCount, agent: old.agent)
    }
    return order.compactMap { rows[$0] }
}
