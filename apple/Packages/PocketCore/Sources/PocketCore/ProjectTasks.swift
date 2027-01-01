import Foundation

/// ProjectTasks.kt: a message the reader chose to follow becomes a task card.
/// Only deliberately followed messages are kept. Native turn IDs are scoped to their original thread.
public struct Follow: Codable, Hashable, Identifiable, Sendable {
    public var thread: ThreadKey
    public var message: String
    public var title: String
    public var project: String
    public var turns: [String]
    public var accepted: Bool
    public var ended: Bool

    public init(thread: ThreadKey, message: String, title: String, project: String, turns: [String], accepted: Bool = false, ended: Bool = false) {
        self.thread = thread; self.message = message; self.title = title; self.project = project
        self.turns = turns; self.accepted = accepted; self.ended = ended
    }

    /// The followed message, scoped to its thread, as JSON `[thread, message]`.
    public var id: String { (try? JSON.array([.string(thread.encoded), .string(message)]).encoded()) ?? "" }

    /// A reply sent in the same conversation continues the task: the new turn is followed too and the task is open again.
    public func attach(owner: ThreadKey, turn: String) -> Follow {
        guard thread == owner, !turn.isEmpty, !turns.contains(turn) else { return self }
        var next = self
        next.turns.append(turn); next.accepted = false; next.ended = false
        return next
    }

    public func json() -> JSON {
        ["thread": .string(thread.encoded), "message": .string(message), "title": .string(title), "cwd": .string(project),
         "turns": .array(turns.map { .string($0) }), "accepted": .bool(accepted), "ended": .bool(ended)]
    }

    /// Reads `json()`; a task without a turn to follow is not a task.
    public init?(json: JSON) {
        guard case .object = json, let thread = ThreadKey(encoded: json["thread"].string) else { return nil }
        let turns = json["turns"].array.map(\.string)
        guard !turns.isEmpty else { return nil }
        self.init(thread: thread, message: json["message"].string, title: json["title"].string, project: json["cwd"].string,
                  turns: turns, accepted: json["accepted"].bool, ended: json["ended"].bool)
    }

    /// UserMessageParsing.parse(...).request: the reader's own words. Codex's attachment wrapper is model context,
    /// not the request, so a message carrying files is titled by what was asked.
    public static func request(_ text: String) -> String {
        let header = "# Files mentioned by the user:", requestHeader = "## My request:"
        let trimmed = String(text.drop { $0.isWhitespace })
        guard trimmed.hasPrefix(header), let range = trimmed.range(of: "\n" + requestHeader, options: .backwards) else { return text }
        return trimmed[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "\n\r "))
    }

    /// The title of a task followed from a message: the request cut to 160 characters, or the conversation's own title.
    public static func title(for text: String, chatTitle: String) -> String {
        let request = request(text).trimmingCharacters(in: .whitespacesAndNewlines)
        let cut = String(request.prefix(160))
        return cut.isEmpty ? chatTitle : cut
    }

    /// What the computer's own Codex is shown when summarizing the followed work: its title and the messages of its turns.
    /// Nil when the timeline holds nothing to summarize.
    public func evidence(_ timeline: Timeline) -> String? {
        let excerpts = timeline.items.filter { turns.contains($0.turnID) && ["userMessage", "agentMessage"].contains($0.kind) }
            .map { $0.kind + ": " + String($0.text.prefix(2000)) }
            .joined(separator: "\n")
        guard !excerpts.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return title + "\n" + String(excerpts.suffix(7000))
    }
}
