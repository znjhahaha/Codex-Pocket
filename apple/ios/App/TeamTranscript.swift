import Foundation
import PocketCore

/// What a conversation row is, as a team's transcript reads it: what the reader wrote, what an agent answered, and
/// the rest (ConversationPresentation.kt's `TranscriptKind`).
enum TeamRowKind { case user, answer, commentary, plan, error, activity, process }

extension ConversationRow {
    var teamKind: TeamRowKind {
        if processID != nil { return .process }
        guard let first = items.first else { return .activity }
        switch first.kind {
        case "userMessage": return .user
        case "agentMessage": return first.raw["phase"].string == "commentary" || first.raw["channel"].string == "commentary" ? .commentary : .answer
        case "plan", "turn/plan/updated": return .plan
        case "error", "turn/error", "thread/error", "turn/failed": return .error
        default: return .activity
        }
    }
}

/// TeamTranscript.kt: one turn of a member, as it stands in the one conversation — who it is, what it was asked and by
/// whom, and the rows of what it did, as its own conversation would show them. `said` is the row of what the reader
/// wrote; it is shown by the first (`leads`) of the members that message addressed, so the words are read once.
struct TeamBlock: Identifiable {
    var key: String
    var member: TeamMember
    var thread: ThreadKey
    var turn: String
    var startedAt: Int64
    var ask: TeamAsk?
    var leads: Bool
    var said: ConversationRow?
    var rows: [ConversationRow]
    var running: Bool
    /// How the turn ended, as its conversation says it (`completed`, `interrupted`, `failed`); empty while it is not known.
    var status: String = ""
    var elapsedMs: Int64? = nil
    var id: String { key }
    /// Who asked, where it was not the reader: `lead`, or another member by name.
    var askedBy: String? {
        guard let ask, !ask.byReader else { return nil }
        return ask.by
    }
    /// A turn that is over and answered nothing: it was stopped, or it failed. Its block says which, or it would be a
    /// name and nothing under it.
    var unanswered: Bool { !running && !rows.contains { $0.teamKind == .answer } && ["interrupted", "failed"].contains(status) }
    /// The round of work this turn belongs to: all that came of one thing said. A computer that does not tell of
    /// chains tells which message of the reader's it was; a turn it tells nothing of is a round by itself.
    var round: String {
        if let ask {
            if !ask.chain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return ask.chain }
            if !ask.dispatch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return ask.dispatch }
        }
        return key
    }
    var review: Bool { ask?.review == true }
    /// What it answered, where it has.
    var answer: String { rows.last { $0.teamKind == .answer }?.items.map(\.text).joined(separator: "\n\n") ?? "" }
    var ended: Bool { !running }
    var failed: Bool { !running && status == "failed" }
}

/// A round of work: the members' turns that came of one thing said, by the reader to members or by the lead, with the
/// turns members asked of one another along the way. `pending` are members the computer says are at work for it whose
/// turn is yet to be read.
struct TeamRound: Identifiable {
    var id: String
    var blocks: [TeamBlock]
    var pending: [TeamMember] = []

    /// What the reader wrote that began it, where it was the reader.
    var said: ConversationRow? { blocks.first { $0.leads }?.said }
    /// Who began it: `user`, `lead`, or (told of only in part) a member.
    var by: String { blocks.first?.ask?.by ?? "user" }
    var members: [TeamMember] {
        var seen = Set<String>()
        return (blocks.map(\.member) + pending).filter { seen.insert($0.name).inserted }
    }
    var running: Bool { !pending.isEmpty || blocks.contains { $0.running } }
    /// The members at work in it now, by name.
    var working: [String] {
        var seen = Set<String>()
        return (blocks.filter(\.running).map(\.member.name) + pending.map(\.name)).filter { seen.insert($0).inserted }
    }
    /// Several took part: it is drawn as one thing, with a head where it parts and a tail where it comes together.
    var shared: Bool { members.count > 1 }
    var review: Bool { blocks.first?.review == true }
    var startedAt: Int64 { blocks.map(\.startedAt).min() ?? 0 }
    /// From its first turn's start to its last turn's end, once all of them have ended and said how long they took.
    var elapsedMs: Int64? {
        if running || blocks.isEmpty || blocks.contains(where: { $0.elapsedMs == nil || $0.startedAt >= TeamTranscript.unknown }) { return nil }
        let end = blocks.map { $0.startedAt + ($0.elapsedMs ?? 0) }.max() ?? 0
        return max(0, end - startedAt)
    }
    var failed: [String] {
        var seen = Set<String>()
        return blocks.filter { $0.failed || $0.unanswered }.map(\.member.name).filter { seen.insert($0).inserted }
    }
}

/// One thing in a conversation with a team: a row of the conversation itself, a turn of one of its members, or where
/// a round of several parts and comes together.
enum TeamEntry: Identifiable {
    case row(ConversationRow)
    /// `round` is the one it belongs to where several took part; a turn that stands alone has none, and shows the reader's words itself.
    case block(TeamBlock, round: TeamRound?)
    case head(TeamRound)
    /// `latest`: nothing has been said in the conversation since, so what comes next is still to be chosen here.
    case tail(TeamRound, latest: Bool)

    var key: String {
        switch self {
        case .row(let row): return row.id
        case .block(let block, _): return block.key
        case .head(let round): return "team-round:\(round.id)"
        case .tail(let round, _): return "team-round-end:\(round.id)"
        }
    }
    var id: String { key }
    /// Asked by another member in the course of the round, not by whoever began it.
    var nested: Bool {
        if case .block(let block, let round) = self, round != nil, let by = block.askedBy, by != "lead" { return true }
        return false
    }
}

/// TeamTranscript.kt: the members' own turns set among the rows of the conversation they are members of.
enum TeamTranscript {
    static let unknown: Int64 = Int64.max / 2

    /// The members' turns, oldest first. `rows` are each member's own rows. A turn whose start is not known yet (it was
    /// begun a moment ago and has only been heard of) is the newest there is.
    static func blocks(room: TeamRoom, computerId: String, timelines: [ThreadKey: Timeline], rows: [ThreadKey: [ConversationRow]]) -> [TeamBlock] {
        var found: [TeamBlock] = []
        for member in room.members where member.begun {
            let thread = member.key(computerId)
            guard let timeline = timelines[thread] else { continue }
            var order: [String] = []
            var grouped: [String: [ConversationRow]] = [:]
            for row in rows[thread] ?? [] {
                guard let turn = row.items.first?.turnID, !turn.isEmpty else { continue }
                if grouped[turn] == nil { order.append(turn); grouped[turn] = [] }
                grouped[turn]?.append(row)
            }
            for (index, turn) in order.enumerated() {
                let own = grouped[turn] ?? []
                let saidIndex = own.firstIndex { $0.teamKind == .user }
                let said = saidIndex.map { own[$0] }
                var ask: TeamAsk?
                if let text = said?.items.first?.text, let split = PocketContext.split(text) { ask = TeamAsk.of(context: split.0, text: split.1) }
                let start = timeline.turns[turn]?.startedAtMilliseconds ?? 0
                let started = start > 0 ? start : unknown + Int64(index)
                let kept: [ConversationRow] = ask != nil && saidIndex != nil ? own.enumerated().filter { $0.offset != saidIndex }.map(\.element) : own
                let running = timeline.activeTurn == turn && !timeline.completedTurns.contains(turn)
                found.append(TeamBlock(key: "team:\(thread.encoded):\(turn)", member: member, thread: thread, turn: turn, startedAt: started, ask: ask,
                                       leads: false, said: ask != nil ? said : nil, rows: kept, running: running,
                                       status: timeline.turns[turn]?.status ?? "", elapsedMs: timeline.turns[turn]?.elapsedMilliseconds))
            }
        }
        let sorted = found.enumerated().sorted { a, b in
            a.element.startedAt != b.element.startedAt ? a.element.startedAt < b.element.startedAt : a.offset < b.offset
        }.map(\.element)
        var shown = Set<String>()
        return sorted.map { block in
            guard let ask = block.ask, ask.byReader else { return block }
            let id = ask.dispatch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? block.key : ask.dispatch
            guard shown.insert(id).inserted else { return block }
            var copy = block
            copy.leads = true
            return copy
        }
    }

    /// The rounds `blocks` make up, in the order they began. `room` says which members are at work for a round with no
    /// turn of theirs read yet.
    static func rounds(_ blocks: [TeamBlock], room: TeamRoom? = nil) -> [String: TeamRound] {
        var order: [String] = []
        var grouped: [String: [TeamBlock]] = [:]
        for block in blocks {
            let id = block.round
            if grouped[id] == nil { order.append(id); grouped[id] = [] }
            grouped[id]?.append(block)
        }
        var result: [String: TeamRound] = [:]
        for id in order {
            let own = grouped[id] ?? []
            let pending = (room?.members ?? []).filter { member in
                guard let asked = member.asked else { return false }
                let chain = asked.chain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? asked.id : asked.chain
                return member.busy && chain == id && !own.contains { $0.member.name == member.name && $0.running }
            }
            result[id] = TeamRound(id: id, blocks: own, pending: pending)
        }
        return result
    }

    /// The conversation's own rows and its members' turns in the order they were begun. A member's turn stands after
    /// the rows of the lead's turn that was under way when it began, and never in the middle of one. A round several
    /// took part in has a head ahead of its first turn and, once all of it has ended, a tail after its last; one the
    /// reader folded away (`shut`, by round) is its head alone.
    static func merge(rows: [ConversationRow], lead: Timeline, blocks: [TeamBlock], room: TeamRoom? = nil, shut: Set<String> = []) -> [TeamEntry] {
        if blocks.isEmpty { return rows.map { .row($0) } }
        let rounds = rounds(blocks, room: room)
        var out: [TeamEntry] = []
        out.reserveCapacity(rows.count + blocks.count + rounds.count * 2)
        func put(_ block: TeamBlock) {
            guard let round = rounds[block.round] else { return }
            if round.shared && round.blocks.first?.key == block.key { out.append(.head(round)) }
            if round.shared && shut.contains(round.id) { return }
            out.append(.block(block, round: round.shared ? round : nil))
            if !round.running && round.blocks.last?.key == block.key { out.append(.tail(round, latest: false)) }
        }
        var next = 0
        var turn: String?
        var time: Int64 = 0
        for row in rows {
            let own = row.items.first?.turnID
            if own != turn {
                turn = own
                if let own, let start = lead.turns[own]?.startedAtMilliseconds, start > 0 { time = start }
                while next < blocks.count && blocks[next].startedAt < time { put(blocks[next]); next += 1 }
            }
            out.append(.row(row))
        }
        while next < blocks.count { put(blocks[next]); next += 1 }
        // Only the tail nothing follows still has something to offer; one of a single turn says nothing else, and goes.
        let last = out.count - 1
        let kept = out.enumerated().filter { index, entry in
            if case .tail(let round, _) = entry { return round.shared || index == last }
            return true
        }.map(\.element)
        return kept.enumerated().map { index, entry in
            if case .tail(let round, _) = entry, index == kept.count - 1 { return .tail(round, latest: true) }
            return entry
        }
    }

    /// What the reader said to members of the conversation `lead` that no member's turn tells of yet.
    static func unsent(_ outgoing: [TeamOutgoing], lead: ThreadKey, blocks: [TeamBlock]) -> [TeamOutgoing] {
        outgoing.filter { sent in
            sent.lead == lead && !blocks.contains { block in
                guard let ask = block.ask, ask.byReader else { return false }
                if let dispatch = sent.dispatch { return ask.dispatch == dispatch }
                return ask.text.trimmingCharacters(in: .whitespacesAndNewlines) == sent.text && block.startedAt >= sent.at - 5_000
            }
        }
    }
}
