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

public struct Timeline: Codable, Sendable {
    public var items: [TimelineItem] = []
    public var activeTurn: String?
    public var completedTurns: Set<String> = []
    public var cursor: EventCursor?
    public var observedTurns: Set<String>?
    public init() {}

    public mutating func snapshot(_ turns: [JSON], older: Bool = false) {
        if !older { activeTurn = nil; completedTurns = []; observedTurns = [] }
        let incoming = turns.flatMap { turn in turn["items"].array.map { TimelineItem(turnID: turn["id"].string, raw: $0, complete: turn["status"].string != "inProgress") } }
        if older { let keys = Set(items.map(\.id)); items = incoming.filter { !keys.contains($0.id) } + items }
        else { items = incoming }
        for turn in turns {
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
        if method == "turn/started", !completedTurns.contains(turn) { activeTurn = turn }
        if method == "turn/completed" { completedTurns.insert(turn); if activeTurn == turn { activeTurn = nil }; for i in items.indices where items[i].turnID == turn { items[i].complete = true }; return }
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
