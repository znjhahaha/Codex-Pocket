import Foundation

/// Where a conversation is to be opened: the message a search found in it.
public struct ConversationJump: Codable, Hashable, Sendable {
    public var key: ThreadKey
    public var role: String
    public var query: String
    public var turnID: String?
    public var itemID: String?
    /// Counts the jumps, so the same message asked for again is taken up again.
    public var serial: Int64
    public init(key: ThreadKey, role: String, query: String, turnID: String? = nil, itemID: String? = nil, serial: Int64 = 0) {
        self.key = key; self.role = role; self.query = query; self.turnID = turnID; self.itemID = itemID; self.serial = serial
    }

    /// The message in what the phone holds of the conversation: by its own name, else (a runtime may number the items
    /// of a turn differently from the saved history) the message of that turn that says the words.
    public func find(in timeline: Timeline) -> TimelineItem? {
        let type = role == "user" ? "userMessage" : "agentMessage"
        let messages = timeline.items.filter { $0.kind == type }
        if let itemID, let found = messages.first(where: { $0.itemID == itemID && (turnID == nil || $0.turnID == turnID) }) { return found }
        func says(_ item: TimelineItem) -> Bool { item.text.range(of: query, options: .caseInsensitive) != nil }
        if let turnID { return messages.last { $0.turnID == turnID && says($0) } }
        if itemID == nil { return messages.last { says($0) } }
        return nil
    }
}
