import Foundation
import PocketCore

/// Value input gives projection cancellation a precise fence, including item
/// completion/status changes whose text and native IDs did not change.
struct ConversationProjectionInput: Equatable, Sendable {
    let items: [TimelineItem]
    let turns: [String: TimelineTurn]
    let activeTurn: String?
    let completedTurns: Set<String>
    let expanded: Set<String>
    let blocked: Set<String>
    init(timeline: Timeline, expanded: Set<String>, blocked: Set<String>) {
        items = timeline.items; turns = timeline.turns; activeTurn = timeline.activeTurn; completedTurns = timeline.completedTurns
        self.expanded = expanded; self.blocked = blocked
    }
    func rows() -> [ConversationRow] {
        var timeline = Timeline(); timeline.items = items; timeline.turns = turns; timeline.activeTurn = activeTurn
        return ConversationPresentation.rows(timeline, expanded: expanded, blockedTurns: blocked)
    }
}
