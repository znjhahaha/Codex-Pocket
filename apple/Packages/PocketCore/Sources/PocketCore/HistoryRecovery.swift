import Foundation

public enum HistorySource: String, Sendable { case persisted, native }
public protocol WireRejection: Error { var code: String { get } }

public struct HistoryPage: Sendable {
    public var turns: [JSON]
    public var next: JSON
    public var watermark: EventCursor?
    public var source: HistorySource
    public init(turns: [JSON], next: JSON = .null, watermark: EventCursor? = nil, source: HistorySource = .persisted) {
        self.turns = turns; self.next = next; self.watermark = watermark; self.source = source
    }
}

/// Reads are safe to repeat. A cursor always stays with the source that issued it.
public enum HistoryReader {
    public static func preferredSource(runtime: Runtime?, persistedAvailable: Bool) -> HistorySource {
        if persistedAvailable, runtime?.source == "desktop" { return .persisted }
        return runtime?.supports("thread/read") == true || !persistedAvailable ? .native : .persisted
    }
    public static func read(transport: any PocketTransport, chat: Chat, source: HistorySource,
                            cursor: JSON = .null, knownTurns: Set<String> = [], nativePaging: Bool = false,
                            persistedFallback: Bool = false) async throws -> HistoryPage {
        do {
            return try await readSource(transport: transport, chat: chat, source: source, cursor: cursor, knownTurns: knownTurns, nativePaging: nativePaging)
        } catch let error as any WireRejection where source == .native && persistedFallback &&
            ["native_history_unavailable", "runtime_offline", "runtime_unavailable", "unsupported", "-32601"].contains(error.code) {
            // A native cursor is opaque to the persisted reader. Start its own catch-up from the
            // latest page, retaining the actual source/cursor returned to the caller.
            return try await readSource(transport: transport, chat: chat, source: .persisted, knownTurns: knownTurns)
        }
    }
    private static func readSource(transport: any PocketTransport, chat: Chat, source: HistorySource,
                            cursor: JSON = .null, knownTurns: Set<String> = [], nativePaging: Bool = false) async throws -> HistoryPage {
        func request(_ method: String, _ params: JSON) async throws -> JSON {
            try Task.checkCancellation()
            return try await transport.request(method: method, params: params, commandID: nil, timeout: 15_000)
        }
        func native(_ method: String, _ params: JSON) async throws -> JSON {
            try await request("codex/request", ["runtimeId": .string(chat.runtimeID), "method": .string(method), "params": params])
        }
        func parse(_ value: JSON) throws -> EventCursor? {
            let raw = value["pocketCursor"]
            if raw.isNull { return nil }
            guard !raw["epoch"].string.isEmpty, case .integer(let sequence) = raw["sequence"], sequence >= 0 else { throw PocketError.protocolFailure("history_watermark") }
            return EventCursor(epoch: raw["epoch"].string, sequence: sequence)
        }
        if source == .native, !nativePaging {
            let raw = try await native("thread/read", ["threadId": .string(chat.key.thread), "includeTurns": true])
            guard raw["thread"]["id"].string == chat.key.thread else { throw PocketError.protocolFailure("history_identity") }
            return HistoryPage(turns: raw["thread"]["turns"].array, watermark: try parse(raw), source: .native)
        }
        if source == .native, cursor.isNull {
            let metadata = try await native("thread/read", ["threadId": .string(chat.key.thread), "includeTurns": false])
            guard metadata["thread"]["id"].string == chat.key.thread else { throw PocketError.protocolFailure("history_identity") }
        }
        var next = cursor, seen: Set<JSON> = [], turns: [JSON] = [], watermark: EventCursor?, epoch: String?
        repeat {
            if !next.isNull, !seen.insert(next).inserted { throw PocketError.protocolFailure("history_cursor") }
            let raw: JSON
            if source == .persisted {
                var params = chat.key.selector.merging(["limit": 30]); if !next.isNull { params["cursor"] = next }
                raw = try await request("threads/history/read", params)
                guard raw["thread"]["id"].string == chat.key.thread else { throw PocketError.protocolFailure("history_identity") }
                if let prior = epoch, let incoming = raw["historyEpoch"].optionalString, prior != incoming { throw PocketError.protocolFailure("history_reader_changed") }
                epoch = raw["historyEpoch"].optionalString ?? epoch
            } else {
                var params: JSON = ["threadId": .string(chat.key.thread), "limit": 30, "sortDirection": "desc", "itemsView": "full"]
                if !next.isNull { params["cursor"] = next }
                raw = try await native("thread/turns/list", params)
            }
            let pageWatermark = try parse(raw)
            if source == .native, pageWatermark == nil {
                return try await readSource(transport: transport, chat: chat, source: .native, knownTurns: knownTurns, nativePaging: false)
            }
            if let first = watermark, let page = pageWatermark {
                guard first.epoch == page.epoch else { throw PocketError.protocolFailure("history_epoch") }
                // Pages read at different fences cannot share one delta replay boundary.
                if source == .native, first != page {
                    return try await readSource(transport: transport, chat: chat, source: .native, nativePaging: false)
                }
            }
            if turns.isEmpty { watermark = pageWatermark }
            let page = Array(raw["data"].array.reversed())
            let existing = Set(turns.map { $0["id"].string })
            turns = page.filter { !existing.contains($0["id"].string) } + turns
            next = raw["nextCursor"]
            if !cursor.isNull || knownTurns.isEmpty || turns.contains(where: { knownTurns.contains($0["id"].string) }) { break }
        } while !next.isNull
        return HistoryPage(turns: turns, next: next, watermark: watermark, source: source)
    }
}

public enum HistoryMerge {
    public struct Result: Sendable { public var timeline: Timeline; public var liveTurns: Set<String>; public var keptPrefix: Bool }
    public static func apply(_ page: HistoryPage, to current: Timeline, events: [JSON], liveTurns: Set<String>, older: Bool) throws -> Result {
        if older {
            var next = current
            let currentTurns = Set(current.items.map(\.turnID)).union(current.completedTurns).union(current.turns.keys)
            let prefix = page.turns.filter { !currentTurns.contains($0["id"].string) }.flatMap { turn in turn["items"].array.map { TimelineItem(turnID: turn["id"].string, raw: $0, complete: turn["status"].string != "inProgress") } }
            next.items = prefix + current.items
            for turn in page.turns where !currentTurns.contains(turn["id"].string) && ["completed", "failed", "interrupted"].contains(turn["status"].string) {
                next.completedTurns.insert(turn["id"].string)
            }
            for turn in page.turns where !currentTurns.contains(turn["id"].string) && !turn["id"].string.isEmpty {
                next.turns[turn["id"].string] = TimelineTurn(turn)
            }
            let retained = page.source == .native ? liveTurns.union(page.turns.map { $0["id"].string }) : liveTurns
            next.observedTurns = retained
            // Paging cannot resurrect an old active turn or change the current terminal state.
            return Result(timeline: next, liveTurns: retained, keptPrefix: true)
        }
        var next = Timeline(); next.snapshot(page.turns)
        next.retainMetadata(from: current, ids: Set(next.turns.keys), authoritative: false)
        let incomingTurns = Set(page.turns.map { $0["id"].string })
        let firstOverlap = current.items.firstIndex { incomingTurns.contains($0.turnID) }
        let prefix = firstOverlap.map { Array(current.items.prefix($0)) } ?? []
        next.items = prefix + next.items
        let prefixTurns = Set(prefix.map(\.turnID))
        next.completedTurns.formUnion(current.completedTurns.intersection(prefixTurns))
        next.retainMetadata(from: current, ids: prefixTurns, authoritative: true)
        // Itemless ancestors are needed to decide whether a linked task ended.
        var ancestors = Array(next.turns.values.compactMap { $0.rootID ?? $0.observedParentID })
        var visited = Set<String>()
        while let id = ancestors.popLast() {
            guard visited.insert(id).inserted else { continue }
            if next.turns[id] == nil, let info = current.turns[id] { next.turns[id] = info }
            if let info = next.turns[id], let parent = info.rootID ?? info.observedParentID { ancestors.append(parent) }
        }
        var retained = liveTurns
        if let watermark = page.watermark {
            next.cursor = watermark
            // Native authority remains stronger than disk until disk catches up, even when no
            // event arrives after this snapshot. Keep it with the cached rows across reconnects.
            retained = liveTurns.intersection(prefixTurns).union(incomingTurns)
            for envelope in events {
                let raw = envelope["cursor"].isNull ? envelope : envelope["cursor"]
                guard raw["epoch"].string == watermark.epoch else { throw PocketError.protocolFailure("history_epoch") }
                if raw["sequence"].int > (next.cursor?.sequence ?? watermark.sequence) {
                    let event = envelope["event"], params = event["params"]
                    next.apply(event)
                    next.cursor = EventCursor(epoch: watermark.epoch, sequence: raw["sequence"].int)
                    let turn = params["turnId"].optionalString ?? params["turn"]["id"].string
                    if !turn.isEmpty { retained.insert(turn) }
                }
            }
        } else {
            next.cursor = current.cursor
            // Unfenced snapshots cannot say which deltas they contain. Overlay full observed turns;
            // never append those deltas to potentially already-updated snapshot text.
            var seen: Set<String> = []
            let order = (current.items.map(\.turnID) + [current.activeTurn].compactMap { $0 } + current.turns.keys.sorted()).filter { liveTurns.contains($0) && seen.insert($0).inserted }
            for turn in order {
                let live = current.items.filter { $0.turnID == turn }
                let saved = next.items.filter { $0.turnID == turn }
                if !current.completedTurns.contains(turn), next.completedTurns.contains(turn), !live.isEmpty,
                   live.allSatisfy({ row in saved.contains { candidate in
                       candidate.id == row.id && (candidate.raw == row.raw ||
                           (["agentMessage", "plan", "reasoning", "commandExecution"].contains(row.kind) && candidate.kind == row.kind && candidate.text.hasPrefix(row.text)))
                   } }) {
                    // A terminal disk record that contains every observed byte can settle a missed
                    // completion event; a shorter stale record still cannot replace live output.
                    retained.remove(turn); continue
                }
                if current.activeTurn != turn, live == saved, current.completedTurns.contains(turn) == next.completedTurns.contains(turn), current.turns[turn]?.status == next.turns[turn]?.status { retained.remove(turn); continue }
                let position = next.items.firstIndex { $0.turnID == turn } ?? next.items.endIndex
                next.items.removeAll { $0.turnID == turn }
                next.items.insert(contentsOf: live, at: min(position, next.items.endIndex))
                if current.completedTurns.contains(turn) { next.completedTurns.insert(turn); if next.activeTurn == turn { next.activeTurn = nil } }
                else { next.completedTurns.remove(turn) }
                next.retainMetadata(from: current, ids: [turn], authoritative: true)
            }
            if let active = current.activeTurn, retained.contains(active) { next.activeTurn = active }
        }
        next.observedTurns = retained
        return Result(timeline: next, liveTurns: retained, keptPrefix: !prefix.isEmpty)
    }
}
