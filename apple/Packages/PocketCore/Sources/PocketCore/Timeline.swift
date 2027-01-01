import Foundation

public struct EventCursor: Codable, Hashable, Sendable {
    public var epoch: String
    public var sequence: Int64
    public init(epoch: String, sequence: Int64) { self.epoch = epoch; self.sequence = sequence }
    public var json: JSON { ["epoch": .string(epoch), "sequence": .integer(sequence)] }
}

public enum EventResult: Equatable { case applied, duplicate, snapshotRequired }

public struct TimelineItem: Codable, Identifiable, Hashable, Sendable {
    public var turnID: String
    public var raw: JSON
    public var complete: Bool
    public init(turnID: String, raw: JSON, complete: Bool = true) { self.turnID = turnID; self.raw = raw; self.complete = complete }
    public var itemID: String { raw["id"].string }
    public var id: String { (try? JSON.array([.string(turnID), .string(itemID)]).encoded()) ?? "" }
    public var kind: String { raw["type"].string }
    public var text: String {
        switch kind {
        case "userMessage": return raw["content"].array.filter { $0["type"].string == "text" }.map { $0["text"].string }.joined(separator: "\n")
        case "reasoning": return raw["summary"].array.compactMap { part in
            if !part.string.isEmpty { return part.string }
            return ["", "summary_text"].contains(part["type"].string) ? part["text"].optionalString : nil
        }.joined(separator: "\n\n")
        case "commandExecution": return [raw["command"].string, raw["aggregatedOutput"].string].filter { !$0.isEmpty }.joined(separator: "\n\n")
        case "mcpToolCall": return raw["result"]["content"].array.filter { $0["type"].string == "text" }.map { $0["text"].string }.joined(separator: "\n")
        default: return raw["text"].optionalString ?? raw["output"].string
        }
    }
    public var diff: String {
        raw["changes"].array.map { "--- \($0["path"].string)\n\($0["diff"].string)" }.joined(separator: "\n\n")
    }
    public var activityTitle: String {
        if kind == "functionCallOutput", raw["pocketViewedImageGallery"].bool {
            let count = raw["toolOutputBlocks"].array.filter { $0["type"].string == "image" }.count
            if count > 0 { return "已查看 \(count) 张图像" }
        }
        if kind == "mcpToolCall" {
            let server = raw["server"].string; let tool = raw["tool"].string
            if server.contains("cua") || tool.contains("cua_repl") || server.contains("computer") {
                return raw["arguments"]["title"].optionalString ?? "操作电脑"
            }
            return raw["tool"].optionalString ?? "使用工具"
        }
        switch kind { case "commandExecution": return "运行命令"; case "fileChange": return "修改文件"; case "reasoning": return "思考摘要"; case "webSearch": return "搜索网页"; default: return kind }
    }
    public var media: [JSON] {
        let blocks = raw["toolOutputBlocks"].isNull ? raw["result"]["content"].array : raw["toolOutputBlocks"].array
        return (blocks + raw["content"].array).filter { !$0["mediaId"].string.isEmpty }.map {
            $0.merging(["turnId": .string(turnID), "itemId": .string(itemID)])
        }
    }
}

/// Native status is kept separately from the terminal-turn set, which also
/// includes failed and interrupted turns. Old caches have no such evidence.
public struct TimelineTurn: Codable, Hashable, Sendable {
    public var id: String
    public var rootID: String?
    public var status: String
    public var startedAtMilliseconds: Int64?
    public var completedAtMilliseconds: Int64?
    public var durationMilliseconds: Int64?
    public var observedParentID: String?
    public var observedDurationMilliseconds: Int64?
    public var elapsedMilliseconds: Int64? {
        if let durationMilliseconds { return durationMilliseconds }
        if let start = startedAtMilliseconds, let end = completedAtMilliseconds, end >= start { return end - start }
        return observedDurationMilliseconds
    }
    public var observed: Bool { durationMilliseconds == nil && (startedAtMilliseconds == nil || completedAtMilliseconds == nil) && observedDurationMilliseconds != nil }
    public init(_ raw: JSON, id: String? = nil, status: String? = nil) {
        self.id = id ?? raw["id"].string
        rootID = raw["rootTurnId"].optionalString
        self.status = status ?? raw["status"].string
        func positive(_ key: String) -> Int64? { if case .integer(let value) = raw[key], value >= 0 { return value }; return nil }
        func milliseconds(_ key: String) -> Int64? { guard let value = positive(key), value <= Int64.max / 1000 else { return nil }; return value * 1000 }
        startedAtMilliseconds = milliseconds("startedAt")
        completedAtMilliseconds = milliseconds("completedAt")
        durationMilliseconds = positive("durationMs")
    }
    public func keepingOptionalMetadata(from old: TimelineTurn?) -> TimelineTurn {
        guard let old, old.id == id else { return self }
        var result = self
        let keepFinished = status != "inProgress" || old.status == "inProgress"
        result.rootID = rootID ?? old.rootID
        result.startedAtMilliseconds = startedAtMilliseconds ?? old.startedAtMilliseconds
        result.completedAtMilliseconds = completedAtMilliseconds ?? (keepFinished ? old.completedAtMilliseconds : nil)
        result.durationMilliseconds = durationMilliseconds ?? (keepFinished ? old.durationMilliseconds : nil)
        result.observedParentID = observedParentID ?? old.observedParentID
        if status == old.status { result.observedDurationMilliseconds = observedDurationMilliseconds ?? old.observedDurationMilliseconds }
        return result
    }
}

public struct Timeline: Codable, Sendable {
    public var items: [TimelineItem] = []
    public var activeTurn: String?
    public var completedTurns: Set<String> = []
    public var cursor: EventCursor?
    public var observedTurns: Set<String>?
    public var turns: [String: TimelineTurn] = [:]
    /// The latest native plan snapshot of each turn (`turn/plan/updated`), kept apart from the displayed items.
    public var plans: [String: JSON] = [:]
    // Monotonic observations belong to this process, never the on-disk cache.
    private var observedStarts: [String: TimeInterval] = [:]
    public init() {}

    private enum CodingKeys: String, CodingKey { case items, activeTurn, completedTurns, cursor, observedTurns, turns, plans }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        items = try values.decode([TimelineItem].self, forKey: .items)
        activeTurn = try values.decodeIfPresent(String.self, forKey: .activeTurn)
        completedTurns = try values.decode(Set<String>.self, forKey: .completedTurns)
        cursor = try values.decodeIfPresent(EventCursor.self, forKey: .cursor)
        observedTurns = try values.decodeIfPresent(Set<String>.self, forKey: .observedTurns)
        turns = try values.decodeIfPresent([String: TimelineTurn].self, forKey: .turns) ?? [:]
        plans = try values.decodeIfPresent([String: JSON].self, forKey: .plans) ?? [:]
    }

    public mutating func recordConfirmedSteer(expectedTurn: String, returnedTurn: String) {
        guard !expectedTurn.isEmpty, !returnedTurn.isEmpty, expectedTurn != returnedTurn else { return }
        var info = turns[returnedTurn] ?? TimelineTurn([:], id: returnedTurn)
        info.observedParentID = info.observedParentID ?? expectedTurn
        turns[returnedTurn] = info
    }

    /// Missing optional native fields may be retained; status always comes from
    /// whichever snapshot/live source the history merger chose for the rows.
    mutating func retainMetadata(from previous: Timeline, ids: Set<String>, authoritative: Bool) {
        for id in ids {
            if authoritative { if let info = previous.turns[id] { turns[id] = info } else { turns.removeValue(forKey: id) } }
            else if let info = turns[id] { turns[id] = info.keepingOptionalMetadata(from: previous.turns[id]) }
            else if let info = previous.turns[id] { turns[id] = info }
            if turns[id]?.status == "inProgress", previous.turns[id]?.status == "inProgress" { observedStarts[id] = previous.observedStarts[id] }
        }
    }

    public mutating func snapshot(_ turns: [JSON], older: Bool = false) {
        let previous = self.turns
        if !older { activeTurn = nil; completedTurns = []; observedTurns = [] }
        if !older { self.turns = [:]; observedStarts = [:] }
        let incoming = turns.flatMap { turn in turn["items"].array.map { TimelineItem(turnID: turn["id"].string, raw: $0, complete: turn["status"].string != "inProgress") } }
        if older { let keys = Set(items.map(\.id)); items = incoming.filter { !keys.contains($0.id) } + items }
        else { items = incoming }
        for turn in turns {
            let id = turn["id"].string
            if !id.isEmpty, !older || self.turns[id] == nil {
                self.turns[id] = TimelineTurn(turn).keepingOptionalMetadata(from: previous[id])
            }
            if turn["status"].string == "inProgress" { activeTurn = turn["id"].string }
            else if ["completed", "failed", "interrupted"].contains(turn["status"].string) {
                completedTurns.insert(turn["id"].string)
                if activeTurn == turn["id"].string { activeTurn = nil }
            }
        }
    }
    public mutating func consume(_ envelope: JSON) -> EventResult {
        let incoming = EventCursor(epoch: envelope["epoch"].string, sequence: envelope["sequence"].int)
        guard !incoming.epoch.isEmpty, incoming.sequence > 0 else { return .snapshotRequired }
        if let cursor {
            if cursor.epoch == incoming.epoch, incoming.sequence <= cursor.sequence { return .duplicate }
            guard cursor.epoch == incoming.epoch, incoming.sequence == cursor.sequence + 1 else { return .snapshotRequired }
        } else if incoming.sequence != 1 { return .snapshotRequired }
        cursor = incoming; apply(envelope["event"]); return .applied
    }
    /// Called only after the repository validates the shared per-runtime event sequence.
    public mutating func apply(_ event: JSON) {
        let method = event["method"].string, p = event["params"]
        let turn = p["turnId"].optionalString ?? p["turn"]["id"].string
        if !turn.isEmpty { observedTurns = (observedTurns ?? []).union([turn]) }
        if method == "turn/plan/updated", !turn.isEmpty { plans[turn] = event }
        if method == "turn/started", !turn.isEmpty, !completedTurns.contains(turn) {
            let old = turns[turn]
            if old == nil || old?.status.isEmpty == true { observedStarts[turn] = ProcessInfo.processInfo.systemUptime }
            turns[turn] = TimelineTurn(p["turn"], id: turn, status: "inProgress").keepingOptionalMetadata(from: old)
            activeTurn = turn
        }
        if method == "turn/completed", !turn.isEmpty {
            var info = TimelineTurn(p["turn"], id: turn, status: p["turn"]["status"].optionalString ?? "completed").keepingOptionalMetadata(from: turns[turn])
            if let started = observedStarts.removeValue(forKey: turn) {
                info.observedDurationMilliseconds = Int64(max(0, ProcessInfo.processInfo.systemUptime - started) * 1000)
            }
            turns[turn] = info
            completedTurns.insert(turn)
            if activeTurn == turn { activeTurn = nil }
            for i in items.indices where items[i].turnID == turn { items[i].complete = true }
            return
        }
        if method == "item/started" || method == "item/completed" {
            let item = TimelineItem(turnID: turn, raw: p["item"], complete: method == "item/completed")
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                if method == "item/completed" { items[index] = item }
            } else if !completedTurns.contains(turn) || method == "item/completed" { items.append(item) }
            return
        }
        let deltaTypes = ["item/agentMessage/delta": "agentMessage", "item/plan/delta": "plan", "item/commandExecution/outputDelta": "commandExecution", "item/reasoning/summaryTextDelta": "reasoning"]
        guard let kind = deltaTypes[method], !p["itemId"].string.isEmpty, !completedTurns.contains(turn) else { return }
        if !items.contains(where: { $0.turnID == turn && $0.itemID == p["itemId"].string }) {
            items.append(TimelineItem(turnID: turn, raw: ["id": p["itemId"], "type": .string(kind)], complete: false))
        }
        guard let index = items.firstIndex(where: { $0.turnID == turn && $0.itemID == p["itemId"].string }), !items[index].complete else { return }
        if kind == "reasoning" {
            var parts = items[index].raw["summary"].array
            let part = Int(p["summaryIndex"].int)
            guard (0...1024).contains(part) else { return }
            while parts.count <= part { parts.append(["type": "summary_text", "text": ""]) }
            parts[part]["text"] = .string(parts[part]["text"].string + p["delta"].string)
            items[index].raw["summary"] = .array(parts)
        } else {
            let key = kind == "commandExecution" ? "aggregatedOutput" : "text"
            items[index].raw[key] = .string(items[index].raw[key].string + p["delta"].string)
        }
    }
}
