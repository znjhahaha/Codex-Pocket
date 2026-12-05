import Foundation

public struct AssistantTimelineRow: Identifiable, Sendable {
    public enum Kind: Equatable, Sendable { case message, task, group, question, endedQuestion, recovery, handoff, delivery, history, result, activity }
    public var id: String
    public var kind: Kind
    public var value: JSON
    public var message: AssistantMessage?
    public var atMs: Int64?
}

/// Android AssistantChatTimeline: stable event order, coordinator reply deduplication,
/// task creation times and activity next to its actual reply. Untimed rows stay untimed.
public enum AssistantTimeline {
    public static func rows(_ state: AssistantState) -> [AssistantTimelineRow] {
        let raw = selectedSnapshot(state), events = raw["events"].array, operations = raw["operations"].array
        func opTime(_ id: String, last: Bool = false) -> Int64? {
            let times = events.filter { $0["operation_id"].string == id }.compactMap { time($0, "at_ms") }
            return last ? times.max() : times.min()
        }
        var replies = events.filter { $0["kind"].string == "summary" && !$0["detail"].string.isEmpty }.compactMap { event in
            AssistantMessage(["id": .string("event:" + event["id"].string), "role": "Assistant", "text": event["detail"], "operationId": event["operation_id"], "atMs": event["at_ms"], "eventId": event["id"], "memberId": event["member_id"]])
        }
        for operation in operations where operation["role"].string == "Coordinator" && operation["phase"].string == "Completed" && !operation["result"].string.isEmpty {
            if !replies.contains(where: { $0.operation == operation["id"].string && $0.text == operation["result"].string }),
               let message = AssistantMessage(["id": .string("operation:" + operation["id"].string + ":result"), "role": "Assistant", "text": operation["result"], "operationId": operation["id"], "atMs": opTime(operation["id"].string, last: true).map(JSON.integer) ?? .null]) { replies.append(message) }
        }
        var messages = state.messages
        if let live = state.streamOperation, !state.streamText.isEmpty,
           !operations.contains(where: { $0["id"].string == live && ["Completed", "Failed", "Paused"].contains($0["phase"].string) }) {
            if let index = messages.lastIndex(where: { $0.operation == live && $0.role == "Assistant" }) {
                if !messages[index].text.hasPrefix(state.streamText) { messages[index].text = state.streamText }
            } else if let message = AssistantMessage(["id": .string("stream:" + live), "role": "Assistant", "text": .string(state.streamText), "operationId": .string(live)]) { messages.append(message) }
        }
        let itemOperations = Set(messages.filter { $0.role == "Assistant" && $0.id.hasPrefix("assistant-item:") }.compactMap(\.operation))
        replies.removeAll { $0.operation.map(itemOperations.contains) ?? false }
        messages = messages.map { message in
            var next = message
            if next.atMs == nil, next.role == "Assistant", next.operation != nil { next.atMs = replies.first { $0.operation == next.operation && $0.text == next.text }?.atMs }
            return next
        }
        for reply in replies where !messages.contains(where: { $0.role == "Assistant" && (($0.eventID != nil && $0.eventID == reply.eventID) || ($0.operation != nil && $0.operation == reply.operation && $0.text == reply.text && ($0.memberID == nil || reply.memberID == nil || $0.memberID == reply.memberID))) }) { messages.append(reply) }
        var seen = Set<String>(), rows: [AssistantTimelineRow] = []
        for var message in messages where seen.insert(message.id).inserted {
            if message.role == "Assistant" { message.text = displayText(message.text); if message.text.isEmpty { continue } }
            rows.append(AssistantTimelineRow(id: "message:" + message.id, kind: .message, value: [:], message: message, atMs: message.atMs))
        }
        func append(_ kind: AssistantTimelineRow.Kind, _ key: String, _ value: JSON, _ at: Int64?) { rows.append(AssistantTimelineRow(id: key, kind: kind, value: value, atMs: at)) }
        func taskTime(_ task: JSON) -> Int64? {
            if let created = time(job(task, raw: raw), "createdAtMs") { return created }
            let ids = Set(operations.filter { $0["task_id"] == task["id"] }.map { $0["id"].string })
            return events.filter { $0["task_id"] == task["id"] || ids.contains($0["operation_id"].string) || (!$0["operation_id"].isNull && $0["operation_id"] == task["active_run_id"]) }.compactMap { time($0, "at_ms") }.min()
                ?? raw["artifacts"].array.filter { $0["taskId"] == task["id"] }.compactMap { time($0, "createdAtMs") }.min()
        }
        var grouped = Set<String>()
        for group in unique(raw["groups"].array) {
            let tasks = unique(raw["tasks"].array).filter { task in
                !grouped.contains(task["id"].string) && (group["task_ids"].array.contains(task["id"]) || raw["assignments"].array.contains { $0["task_id"] == task["id"] && $0["group_id"] == group["id"] })
            }
            if tasks.isEmpty { continue }
            grouped.formUnion(tasks.map { $0["id"].string })
            append(.group, "group:" + group["id"].string, group.merging(["tasks": .array(tasks)]), (tasks.compactMap(taskTime) + events.filter { $0["group_id"] == group["id"] }.compactMap { time($0, "at_ms") }).min())
        }
        for task in unique(raw["tasks"].array) where !grouped.contains(task["id"].string) { append(.task, "task:" + task["id"].string, task, taskTime(task)) }
        for operation in unique(operations) {
            let id = operation["id"].string, at = opTime(id, last: true), question = operation["question"]
            if !question.isNull, !raw["questionHistory"].array.contains(where: { $0["operationId"].string == id && $0["requestId"] == question["request_id"] }) { append(.question, "question:" + id, operation, at) }
            if operation["handoffRecovery"]["action"].string == "resume_original_handoff", operation["role"].string == "Coordinator", operation["phase"].string == "Paused", operation["suspended"] == false, operation["mapping"].isNull { append(.handoff, "handoff:" + id, operation, at) }
            for held in heldInputs(operation) { append(.endedQuestion, "ended:\(id):\(held["call_id"].string)", held, at) }
            if operation["role"].string == "Execution", ["Completed", "Failed"].contains(operation["phase"].string), !operation["result"].string.isEmpty,
               !raw["groups"].array.contains(where: { $0["requires_summary"].bool && $0["task_ids"].array.contains(operation["task_id"]) }),
               !messages.contains(where: { $0.role == "Assistant" && $0.operation == id && $0.text == operation["result"].string }) { append(.result, "result:" + id, operation, at) }
        }
        for delivery in unique(raw["deliveries"].array) where delivery["status"].string != "sent" { append(.delivery, "delivery:" + delivery["id"].string, delivery, time(delivery, "at_ms")) }
        for history in unique(raw["questionHistory"].array) { append(.history, "history:" + history["id"].string, history, time(history, "atMs")) }
        for request in raw["pendingRequests"].array where request["method"].string == "item/tool/call" && request["recoveryAction"].string == "reject_original_tool_answer" && !request["requestId"].string.isEmpty && operations.contains(where: { $0["id"] == request["operationId"] && $0["role"].string == "Coordinator" }) {
            append(.recovery, "recovery:\(request["operationId"].string):\(request["requestId"].string)", request, opTime(request["operationId"].string, last: true))
        }
        rows = rows.enumerated().sorted { ($0.element.atMs ?? .max, $0.offset) < ($1.element.atMs ?? .max, $1.offset) }.map(\.element)
        for var operation in unique(operations) {
            if operation["id"].string == state.streamOperation, !state.activity.isEmpty { operation["activity"] = .array(state.activity) }
            guard !operation["activity"].array.isEmpty else { continue }
            let id = operation["id"].string
            let at = operation["activity"].array.compactMap { time($0, "startedAtMs") }.min() ?? opTime(id)
            let row = AssistantTimelineRow(id: "activity:" + id, kind: .activity, value: operation, atMs: at)
            if let source = rows.lastIndex(where: { $0.message?.operation == id && $0.message?.role == "Assistant" }) ?? rows.lastIndex(where: { $0.message?.operation == id }) ?? rows.lastIndex(where: { $0.kind == .result && $0.value["id"].string == id }) { rows.insert(row, at: source + 1) }
            else if let at { rows.insert(row, at: rows.firstIndex { ($0.atMs ?? .max) > at } ?? rows.count) }
            else if ["Completed", "Failed", "Paused"].contains(operation["phase"].string) { rows.insert(row, at: 0) }
            else { rows.append(row) }
        }
        return rows
    }
    public static func job(_ task: JSON, raw: JSON) -> JSON { raw["jobs"].array.first { $0["taskId"] == task["id"] || $0["activeTaskId"] == task["id"] } ?? [:] }
    public static func selectedSnapshot(_ state: AssistantState) -> JSON {
        guard !state.conversation.isEmpty else { return state.raw }
        var raw = state.raw
        let tasks = raw["tasks"].array.filter { ($0["conversationId"].optionalString ?? $0["conversation_id"].optionalString) == state.conversation }
        let taskIDs = Set(tasks.map { $0["id"].string })
        let operations = raw["operations"].array.filter { $0["conversationId"].string == state.conversation || taskIDs.contains($0["task_id"].string) || $0["id"] == raw["activeCoordinatorOperationId"] }
        let operationIDs = Set(operations.map { $0["id"].string })
        raw["tasks"] = .array(tasks); raw["operations"] = .array(operations)
        raw["events"] = .array(raw["events"].array.filter { $0["conversationId"].string == state.conversation })
        raw["groups"] = .array(raw["groups"].array.filter { $0["task_ids"].array.contains { taskIDs.contains($0.string) } })
        raw["deliveries"] = .array(raw["deliveries"].array.filter { $0["conversationId"].string == state.conversation })
        for key in ["pendingRequests", "questionHistory"] { raw[key] = .array(raw[key].array.filter { operationIDs.contains($0["operationId"].string) }) }
        return raw
    }
    public static func thread(_ task: JSON, raw: JSON) -> String? {
        job(task, raw: raw)["threadId"].optionalString ?? raw["operations"].array.last { $0["task_id"] == task["id"] && !$0["mapping"]["thread_id"].string.isEmpty }?["mapping"]["thread_id"].optionalString
    }
    public static func heldInputs(_ operation: JSON) -> [JSON] {
        let mapping = operation["mapping"]
        guard mapping["host_generation"] == operation["expected_generation"], !mapping["thread_id"].string.isEmpty, !mapping["turn_id"].string.isEmpty, operation["held_inputs"].array.count <= 32 else { return [] }
        let matching = operation["held_inputs"].array.filter { held in
            held["operation_id"] == operation["id"] && ["host_generation", "thread_id", "turn_id"].allSatisfy { held["mapping"][$0] == mapping[$0] } &&
            ["completed": "Completed", "failed": "Failed", "interrupted": "Paused"][held["native_terminal"].string] == operation["phase"].string &&
            held["question"]["kind"].string == "Input" && !held["question"]["request_id"].string.isEmpty && !held["call_id"].string.isEmpty
        }
        let groups = Dictionary(grouping: matching, by: { $0["call_id"].string })
        return matching.filter { Set(groups[$0["call_id"].string] ?? []).count == 1 }.reduce(into: [JSON]()) { if !$0.contains($1) { $0.append($1) } }
    }
    public static func displayText(_ text: String) -> String {
        var fence: Character?, length = 0
        return text.components(separatedBy: "\n").filter { line in
            let trimmed = line.drop(while: { $0 == " " }); let mark = trimmed.first
            if mark == "`" || mark == "~" {
                let count = trimmed.prefix(while: { $0 == mark }).count
                if count >= 3 {
                    if fence == nil { fence = mark; length = count }
                    else if fence == mark, count >= length, trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty { fence = nil }
                    return true
                }
            }
            return fence != nil || line.range(of: #"^ {0,3}::browser-complete\{title="(?:\\.|[^"\\])*"\}[\t ]*$"#, options: .regularExpression) == nil
        }.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }
    private static func time(_ raw: JSON, _ key: String) -> Int64? { if case .integer(let time) = raw[key] { return time }; return nil }
    private static func unique(_ rows: [JSON]) -> [JSON] { var seen = Set<String>(); return rows.filter { !$0["id"].string.isEmpty && seen.insert($0["id"].string).inserted } }
}
