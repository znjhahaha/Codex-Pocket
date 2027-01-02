import Foundation

/// AgentHistory.kt: the sessions the computer's other agents keep of their own, listed by the computer and brought into
/// Pocket (`agents/history/list`, `agents/history/import`).
public enum AgentHistory {
    /// Said by a helper that brings in the sessions another agent keeps, begun outside Pocket.
    public static let capability = "agents.history.import"
}

/// A session an agent keeps of its own, as the computer lists it: the folder it was in, what it is called, when it last
/// changed (in seconds), and where it already stands here: a conversation (`threadId`), and in a team (`team`) the
/// conversation of a member (`member`) or, with no member, the one that leads it.
public struct AgentSession: Codable, Hashable, Identifiable, Sendable {
    public var sessionId: String
    public var cwd: String
    public var title: String
    public var updatedAt: Int64
    public var threadId: String?
    public var team: String?
    public var member: String?
    public var id: String { sessionId }

    /// It is a conversation here already: bringing it in again only finds that one.
    public var here: Bool { threadId != nil }

    public init(sessionId: String, cwd: String, title: String, updatedAt: Int64, threadId: String? = nil, team: String? = nil, member: String? = nil) {
        self.sessionId = sessionId; self.cwd = cwd; self.title = title; self.updatedAt = updatedAt
        self.threadId = threadId; self.team = team; self.member = member
    }

    public init?(json raw: JSON?) {
        guard let raw, case .object = raw else { return nil }
        let id = raw["sessionId"].string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        let cwd = raw["cwd"].string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cwd.isEmpty else { return nil }
        func text(_ key: String) -> String? {
            let value = raw[key].string
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        }
        self.init(sessionId: id, cwd: cwd, title: AgentHistory.title(raw["title"].string) ?? "", updatedAt: Swift.max(raw["updatedAt"].int, 0),
                  threadId: text("threadId"), team: text("team"), member: text("member"))
    }
}

/// One page of an agent's sessions, newest first, where the next begins, and the config store its conversations here are in.
public struct AgentSessionPage: Codable, Hashable, Sendable {
    public var agent: String
    public var sessions: [AgentSession]
    public var next: String?
    public var store: String

    public init(agent: String, sessions: [AgentSession], next: String? = nil, store: String = "") {
        self.agent = agent; self.sessions = sessions; self.next = next; self.store = store
    }

    public init?(agent: String, raw: JSON) {
        guard case .object = raw else { return nil }
        var seen = Set<String>()
        var sessions: [AgentSession] = []
        for item in raw["data"].array {
            guard let session = AgentSession(json: item), seen.insert(session.sessionId).inserted else { continue }
            sessions.append(session)
        }
        let next = raw["nextCursor"].string
        self.init(agent: agent, sessions: sessions, next: next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : next,
                  store: raw["configStoreId"].string)
    }
}

/// What became of the sessions asked to be brought in: how many came, and why each of the others did not.
public struct HistoryOutcome: Codable, Hashable, Sendable {
    public var brought: Int
    public var failed: [String]

    public init(brought: Int, failed: [String]) { self.brought = brought; self.failed = failed }
}

/// How far back the sessions shown go.
public enum HistorySpan: String, CaseIterable, Codable, Hashable, Sendable {
    case today, week, month, all

    /// The span's own name, as Android's enum names it: what a control for it is told apart by.
    public var name: String {
        switch self {
        case .today: return "Today"
        case .week: return "Week"
        case .month: return "Month"
        case .all: return "All"
        }
    }

    public var label: String {
        switch self {
        case .today: return "今天"
        case .week: return "7 天"
        case .month: return "30 天"
        case .all: return "全部"
        }
    }

    public var seconds: Int64? {
        switch self {
        case .today: return 86_400
        case .week: return 7 * 86_400
        case .month: return 30 * 86_400
        case .all: return nil
        }
    }
}

extension AgentHistory {
    /// A session's title as it is sent back with it: on one line, at most 1024 characters, none where it says nothing.
    public static func title(_ title: String) -> String? {
        var cleaned = ""
        cleaned.reserveCapacity(title.count)
        for character in title {
            // A line break, a tab or any other control character reads as a space between words.
            if character.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0.properties.isWhitespace }) {
                cleaned.append(" ")
            } else {
                cleaned.append(character)
            }
        }
        let joined = cleaned.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        let kept = String(joined.prefix(1024)).trimmingCharacters(in: .whitespacesAndNewlines)
        return kept.isEmpty ? nil : kept
    }

    /// A folder as one name however it was spelled: what two sessions are compared by to be of one project.
    public static func place(_ cwd: String) -> String {
        var value = cwd.replacingOccurrences(of: "\\", with: "/")
        while value.hasSuffix("/") { value.removeLast() }
        return value.lowercased()
    }

    /// The sessions of `all` the filters leave: of the project at `cwd` (any where none), changed within `span` of `now`
    /// (seconds), whose title or folder holds `query`, and, unless `here` asks for them too, none that is a conversation
    /// here already. Newest first, those changed at the same time in the order given.
    public static func shown(_ all: [AgentSession], cwd: String? = nil, span: HistorySpan = .all, query: String = "",
                             here: Bool = false, now: Int64) -> [AgentSession] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let since = span.seconds.map { now - $0 }
        let place = cwd.map(AgentHistory.place)
        let kept = all.enumerated().filter { _, session in
            (place == nil || AgentHistory.place(session.cwd) == place) && (since == nil || session.updatedAt >= since!) && (here || !session.here) &&
                (words.isEmpty || session.title.lowercased().contains(words) || session.cwd.lowercased().contains(words))
        }
        return kept.sorted { left, right in
            if left.element.updatedAt != right.element.updatedAt { return left.element.updatedAt > right.element.updatedAt }
            return left.offset < right.offset
        }.map(\.element)
    }

    /// The projects the sessions of `all` were in, the most used first, each by its folder as it was first spelled.
    public static func projects(_ all: [AgentSession]) -> [String] {
        var order: [String] = []
        var groups: [String: [AgentSession]] = [:]
        for session in all {
            let key = AgentHistory.place(session.cwd)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(session)
        }
        let ranked = order.enumerated().map { index, key in (index: index, key: key, group: groups[key] ?? []) }
            .sorted { left, right in
                if left.group.count != right.group.count { return left.group.count > right.group.count }
                let leftLatest = left.group.map(\.updatedAt).max() ?? 0
                let rightLatest = right.group.map(\.updatedAt).max() ?? 0
                if leftLatest != rightLatest { return leftLatest > rightLatest }
                return left.index < right.index
            }
        return ranked.compactMap { groups[$0.key]?.first?.cwd }
    }
}
