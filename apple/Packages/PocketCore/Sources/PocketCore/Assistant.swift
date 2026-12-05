import Foundation

public struct AssistantMessage: Codable, Identifiable, Sendable {
    public var id: String
    public var role: String
    public var text: String
    public var operation: String?
    public var atMs: Int64?
    public var eventID: String?
    public var memberID: String?
    public init?(_ raw: JSON) {
        guard !raw["id"].string.isEmpty, ["User", "Assistant"].contains(raw["role"].string) else { return nil }
        id = raw["id"].string; role = raw["role"].string; text = raw["text"].string
        operation = raw["operationId"].optionalString ?? raw["operation_id"].optionalString
        atMs = raw["atMs"].isNull ? (raw["at_ms"].isNull ? nil : raw["at_ms"].int) : raw["atMs"].int
        eventID = raw["eventId"].optionalString ?? raw["event_id"].optionalString
        memberID = raw["memberId"].optionalString ?? raw["member_id"].optionalString
    }
}

public struct AssistantState: Codable, Sendable {
    public var raw: JSON = [:]
    public var messages: [AssistantMessage] = []
    public var selectedConversation: String?
    public var nextBefore: JSON = .null
    public var streamCursor: EventCursor?
    public var streamText = ""
    public var streamOperation: String?
    public var activity: [JSON] = []
    public init() {}
    public var runtime: String { raw["runtimeId"].optionalString ?? raw["scopeId"].string }
    public var identity: String { raw["scopeId"].optionalString ?? runtime }
    public var conversation: String { selectedConversation ?? raw["conversationId"].string }
    public var ready: Bool { raw["ready"].bool && raw["enabled"].bool && !raw["paused"].bool && raw["fresh"] != false }
    public var known: Bool { !identity.isEmpty && !conversation.isEmpty }
    public var accepting: Bool { ready && raw["acceptingMessages"] != false }
    public var preparationStatus: String { raw["preparationStatus"].optionalString ?? raw["preparation"]["status"].string }
    public var needsAutomaticPreparation: Bool {
        !ready && failure == nil && raw["fresh"] == true && raw["paused"] != true && raw["dispatchInFlight"] != true &&
            (preparationStatus == "idle" || (preparationStatus.isEmpty && raw["enabled"] == false))
    }
    public func arrivalLine(elapsed: TimeInterval) -> String? {
        guard !ready, failure == nil, raw["paused"] != true else { return nil }
        if elapsed >= 30 { return "电脑上的助理暂时没有响应" }
        return elapsed >= 6 ? "稍等一下" : nil
    }
    public var operations: [JSON] { raw["operations"].array.filter { $0["conversationId"].isNull || $0["conversationId"].string == conversation } }
    public var questions: [JSON] { operations.filter { $0["phase"].string == "Waiting" && !$0["suspended"].bool && !$0["question"].isNull } }
    public var running: Bool { operations.contains { ["Running", "Waiting"].contains($0["phase"].string) && !$0["suspended"].bool } }
    public var failure: String? {
        switch raw["error"].string {
        case "assistant_missing_cli": return "请在电脑上安装或定位 Codex CLI。"
        case "assistant_needs_login": return "请在电脑上登录 Codex。"
        case "assistant_missing_config", "assistant_account_unavailable": return "请在电脑上检查账号与提供商配置。"
        case "", "assistant_preparing", "service_reconciliation_required": break
        default: return "助理准备遇到问题，请在电脑管理页查看。"
        }
        if raw["startupStages"].array.contains(where: { $0["status"].string == "blocked" }) { return "请在电脑管理页完成助理的准备。" }
        return nil
    }
    public var mood: String {
        if failure != nil { return "需你处理" }
        if raw["paused"].bool { return "已暂停" }
        if !questions.isEmpty { return "有事想问你" }
        return running ? "正在忙" : ready ? "在这里" : ""
    }
    public mutating func read(_ value: JSON, older: Bool = false) {
        let page = value["conversationPage"].isNull ? value : value["conversationPage"]
        let incoming = page["messages"].array.compactMap(AssistantMessage.init)
        if older { let ids = Set(messages.map(\.id)); messages = incoming.filter { !ids.contains($0.id) } + messages }
        else { messages = incoming; raw = AssistantQuestionHistory.cacheSafe(value) }
        nextBefore = page["nextBefore"]
        if let operation = streamOperation, messages.contains(where: { $0.operation == operation && $0.role == "Assistant" && $0.text.hasPrefix(streamText) }) {
            streamText = ""; streamOperation = nil
        }
    }
    /// Returns true if a fresh snapshot is required. Live text never authorizes a mutation.
    public mutating func stream(_ frame: JSON) -> Bool {
        guard frame["runtimeId"].string == runtime, !frame["epoch"].string.isEmpty, frame["sequence"].int > 0 else { return false }
        let cursor = EventCursor(epoch: frame["epoch"].string, sequence: frame["sequence"].int)
        if let old = streamCursor, old.epoch == cursor.epoch, cursor.sequence <= old.sequence { return false }
        let contiguous = streamCursor.map { $0.epoch == cursor.epoch && $0.sequence + 1 == cursor.sequence } ?? (cursor.sequence == 1)
        streamCursor = cursor
        if !contiguous { streamText = ""; activity = []; streamOperation = nil }
        if !frame["conversationId"].isNull && frame["conversationId"].string != conversation { return !contiguous }
        let operation = frame["operationId"].string
        if frame["conversationId"].isNull && !operations.contains(where: { $0["id"].string == operation }) { return true }
        switch frame["kind"].string {
        case "coordinator_delta":
            if streamOperation != operation || frame["reset"].bool { streamText = "" }
            streamOperation = operation
            if !frame["messages"].isNull { streamText = frame["messages"].array.map { $0["text"].string }.joined(separator: "\n\n") }
            else { streamText += frame["delta"].string }
            streamText = String(streamText.suffix(65_536))
        case "coordinator_activity": activity = frame["activity"].array
        case "coordinator_done", "attention_opened", "attention_resolved", "job_stage": return true
        default: break
        }
        return !contiguous
    }
}

public enum AssistantSchedule {
    public static func zone(_ name: String, now: Date = Date()) throws -> JSON {
        guard let zone = TimeZone(identifier: name) else { throw PocketError.unavailable("请选择有效时区。") }
        let from = now.addingTimeInterval(-86_400), until = now.addingTimeInterval(400 * 86_400)
        var cursor = from, transitions: [JSON] = []
        while let next = zone.nextDaylightSavingTimeTransition(after: cursor), next < until {
            guard next > cursor, transitions.count < 4096 else { throw PocketError.protocolFailure("timezone") }
            transitions.append(["at_ms": .integer(Int64(next.timeIntervalSince1970 * 1000)), "offset_seconds": .integer(Int64(zone.secondsFromGMT(for: next.addingTimeInterval(1))))])
            cursor = next.addingTimeInterval(1)
        }
        return ["name": .string(name), "from_ms": .integer(Int64(from.timeIntervalSince1970 * 1000)), "until_ms": .integer(Int64(until.timeIntervalSince1970 * 1000)), "initial_offset_seconds": .integer(Int64(zone.secondsFromGMT(for: from))), "transitions": .array(transitions)]
    }
    public static func validatePrompt(_ prompt: String) throws {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, prompt.utf8.count <= 65_536, !prompt.contains("\0") else { throw PocketError.unavailable("请填写要做的事，最多 64 KiB。") }
    }
    public static func spec(prompt: String, kind: String, date: Date, zone: String, interval: Int, now: Date = Date()) throws -> JSON {
        try validatePrompt(prompt)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: zone) ?? .current
        let parts = calendar.dateComponents([.hour, .minute, .weekday], from: date)
        let payload: JSON
        switch kind {
        case "Once":
            guard date > now, date < now.addingTimeInterval(400 * 86400) else { throw PocketError.unavailable("请选择未来 400 天内的时间。") }
            payload = ["Once": ["at_ms": .integer(Int64(date.timeIntervalSince1970 * 1000))]]
        case "Daily": payload = ["Daily": ["hour": .integer(Int64(parts.hour!)), "minute": .integer(Int64(parts.minute!))]]
        case "Weekly": payload = ["Weekly": ["weekday": .integer(Int64((parts.weekday! + 5) % 7)), "hour": .integer(Int64(parts.hour!)), "minute": .integer(Int64(parts.minute!))]]
        case "Interval":
            guard (1...527040).contains(interval) else { throw PocketError.unavailable("间隔需为 1 分钟至 366 天。") }
            payload = ["Interval": ["anchor_ms": .integer(Int64(now.timeIntervalSince1970 * 1000)), "every_ms": .integer(Int64(interval) * 60_000)]]
        default: throw PocketError.unavailable("请选择定时类型。")
        }
        return ["prompt": .string(prompt), "writes": false, "kind": payload, "zone": try self.zone(zone, now: now)]
    }
}
