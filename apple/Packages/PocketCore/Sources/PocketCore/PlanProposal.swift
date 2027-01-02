import CryptoKit
import Foundation

/// A proposal is a native plan item, never an execution-step update or guessed prose.
public struct ProposedPlan: Hashable, Sendable {
    public var turnID: String
    public var itemID: String
    public var content: String
    /// Changes with the plan's identity and its words, so an old confirmation can never implement a newer plan.
    public let revision: String

    public init(turnID: String, itemID: String, content: String) {
        self.turnID = turnID; self.itemID = itemID; self.content = content
        let digest = SHA256.hash(data: Data("\(turnID)\u{0}\(itemID)\u{0}\(content)".utf8))
        revision = digest.map { String(format: "%02x", Int($0)) }.joined()
    }

    public var prompt: String { PlanPresentation.prefix + content }
    public var markdownText: String { content }
    public var markdownFilename: String { "plan-\(revision.prefix(12)).md" }
}

public enum PlanPresentation {
    /// The exact words a message that implements a proposal begins with.
    public static let prefix = "PLEASE IMPLEMENT THIS PLAN:\n"

    /// A plan still being written in the running turn: the card says so, and the reader is not offered it yet.
    public static func isWriting(_ item: TimelineItem, _ timeline: Timeline?, online: Bool) -> Bool {
        guard online, item.kind == "plan", !item.complete, let timeline, timeline.activeTurn == item.turnID,
              !timeline.completedTurns.contains(item.turnID) else { return false }
        let status = timeline.turns[item.turnID]?.status ?? ""
        return !["completed", "failed", "interrupted", "cancelled", "waiting"].contains(status)
    }

    /// The proposal the conversation is waiting on: the last plan item, once its turn finished and nothing came after it.
    public static func latest(_ timeline: Timeline) -> ProposedPlan? {
        if timeline.activeTurn != nil { return nil }
        guard let index = timeline.items.lastIndex(where: { $0.kind == "plan" && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
        let item = timeline.items[index]
        guard item.complete, timeline.turns[item.turnID]?.status == "completed" else { return nil }
        let after = timeline.items[(index + 1)...]
        guard !after.contains(where: { $0.turnID != item.turnID || $0.kind == "userMessage" || ["error", "turn/error", "turn/failed"].contains($0.kind) }) else { return nil }
        return ProposedPlan(turnID: item.turnID, itemID: item.itemID, content: item.text)
    }

    /// Only an exact match to a preceding native proposal may shorten an implementation message.
    public static func implementedProposal(_ message: TimelineItem, _ timeline: Timeline) -> ProposedPlan? {
        guard message.kind == "userMessage", message.text.hasPrefix(prefix), let index = timeline.items.firstIndex(where: { $0.id == message.id }) else { return nil }
        guard let plan = timeline.items[..<index].last(where: { $0.kind == "plan" && $0.complete && message.text == prefix + $0.text }) else { return nil }
        return ProposedPlan(turnID: plan.turnID, itemID: plan.itemID, content: plan.text)
    }
}

/// A separate, revision-scoped editor. Never contains ordinary references or attachments.
public struct PlanFeedbackDraft: Codable, Equatable, Sendable {
    public var chatKey: ThreadKey
    public var runtimeID: String
    public var revision: String
    public var text: String
    /// The conversation's mode before the feedback editor was opened, so leaving it puts the mode back.
    public var previousPlanMode: Bool
    public var previousModeKnown: Bool
    public var previousModePending: Bool
    public var modeRevision: Int64

    public init(chatKey: ThreadKey, runtimeID: String, revision: String, text: String = "", previousPlanMode: Bool = false,
                previousModeKnown: Bool = false, previousModePending: Bool = false, modeRevision: Int64 = 0) {
        self.chatKey = chatKey; self.runtimeID = runtimeID; self.revision = revision; self.text = text
        self.previousPlanMode = previousPlanMode; self.previousModeKnown = previousModeKnown
        self.previousModePending = previousModePending; self.modeRevision = modeRevision
    }

    public func matches(_ key: ThreadKey?, _ runtime: String?, _ plan: ProposedPlan) -> Bool {
        chatKey == key && runtimeID == runtime && revision == plan.revision
    }
}
