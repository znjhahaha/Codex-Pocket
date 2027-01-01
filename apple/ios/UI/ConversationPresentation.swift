import Foundation
import PocketCore

struct ConversationRow: Identifiable, Sendable {
    var items: [TimelineItem]
    var processID: String? = nil
    var processDetail: String? = nil
    var id: String { processID ?? items[0].id }
    var activity: Bool { processID == nil && ConversationPresentation.isActivity(items[0]) }
    var top: CGFloat { processID != nil ? 2 : items[0].kind == "userMessage" ? 16 : items[0].kind == "agentMessage" ? 10 : 2 }
}

/// ConversationPresentation.kt: fold only a contiguous, fully observed task
/// with a completed root and final answer. A terminal flag alone proves no success.
enum ConversationPresentation {
    static func rows(_ timeline: Timeline, expanded: Set<String> = [], blockedTurns: Set<String> = []) -> [ConversationRow] {
        if timeline.items.contains(where: silent) {
            var kept = timeline; kept.items = timeline.items.filter { !silent($0) }
            return rows(kept, expanded: expanded, blockedTurns: blockedTurns)
        }
        var roots: [String: String] = [:], invalid = Set<String>()
        func root(_ turn: String) -> String {
            if let cached = roots[turn] { return cached }
            var current = turn, seen = Set<String>()
            while seen.insert(current).inserted {
                guard let parent = timeline.turns[current].flatMap({ $0.rootID ?? $0.observedParentID }), parent != current else {
                    for id in seen { roots[id] = current }; return current
                }
                current = parent
            }
            invalid.formUnion(seen); return turn
        }
        var spans: [[TimelineItem]] = []
        for item in timeline.items {
            if let previous = spans.last?.last, root(previous.turnID) == root(item.turnID) { spans[spans.count - 1].append(item) }
            else { spans.append([item]) }
        }
        let occurrences = Dictionary(grouping: spans, by: { root($0[0].turnID) }).mapValues(\.count)
        let metadata = Dictionary(grouping: timeline.turns.values, by: { root($0.id) })
        let answered = answeredQuestions(timeline.items)
        var result: [ConversationRow] = []
        for items in spans {
            let task = root(items[0].turnID), finalTurn = items[items.count - 1].turnID
            let turns = Set(items.map(\.turnID)), meta = metadata[task] ?? []
            let visible = items.filter(Self.visible)
            let replies = visible.filter { $0.turnID == finalTurn && $0.kind == "agentMessage" && $0.raw["questions"].array.isEmpty }
            let explicit = replies.filter { ["final", "final_answer"].contains($0.raw["phase"].string) || $0.raw["channel"].string == "final" }
            let answers = explicit.isEmpty ? Array(replies.filter { $0.raw["phase"].string != "commentary" && $0.raw["channel"].string != "commentary" }.suffix(1)) : explicit
            let finalIDs = Set(answers.map(\.id))
            let finals = visible.filter { finalIDs.contains($0.id) || ($0.turnID == finalTurn && $0.kind == "plan" && !$0.text.isEmpty) }
            let firstUser = visible.first { $0.kind == "userMessage" && $0.turnID == task }
            let pending = blockedTurns.contains { root($0) == task } || items.contains { unresolvedRequest($0, answered: answered) } || agentNeedsAttention(items)
            let successful = !meta.isEmpty && meta.allSatisfy { $0.status == "completed" } && !pending &&
                timeline.activeTurn.map { root($0) != task } != false && occurrences[task] == 1 &&
                timeline.turns[task] != nil && turns.allSatisfy { timeline.turns[$0] != nil && !invalid.contains($0) } &&
                firstUser != nil && !finals.isEmpty && finals.allSatisfy(\.complete)
            guard successful, let firstUser else {
                result += rows(visible.filter { $0.kind != "reasoning" && !($0.kind == "contextCompaction" && !$0.complete && $0.turnID == timeline.activeTurn) }); continue
            }
            let kept = Set(finals.map(\.id)).union([firstUser.id])
            // Keep reasoning in the process so expanding never drops a summary segment.
            let process = visible.filter { !kept.contains($0.id) }
            result.append(ConversationRow(items: [firstUser]))
            if !process.isEmpty {
                let id = "process:" + task
                var details: [String] = []
                let durations = meta.compactMap(\.elapsedMilliseconds)
                if durations.count == meta.count {
                    var total: Int64 = 0, overflow = false
                    for value in durations { let sum = total.addingReportingOverflow(value); total = sum.partialValue; overflow = overflow || sum.overflow }
                    if !overflow { details.append((meta.contains(where: \.observed) ? "观察用时 " : "用时 ") + duration(total)) }
                }
                let failures = process.filter(failed).count
                if failures > 0 { details.append("\(failures) 条失败记录") }
                result.append(ConversationRow(items: process, processID: id, processDetail: details.isEmpty ? nil : details.joined(separator: " · ")))
                if expanded.contains(id) { result += process.map { ConversationRow(items: [$0]) } }
            }
            result += finals.map { ConversationRow(items: [$0]) }
        }
        return result
    }
    static func visible(_ item: TimelineItem) -> Bool {
        let hooks: Set<String> = ["hook", "hooks", "hookprompt", "hookstarted", "hookcompleted", "hook_started", "hook_completed", "hook_prompt"]
        return item.raw["pocketContextSource"].string != "runtime-environment" &&
            ![item.kind, item.raw["method"].string].contains { !hooks.isDisjoint(with: $0.lowercased().split(separator: "/").map(String.init)) }
    }
    /// A reply that says nothing. Some services open every step with an assistant message of a single space; Codex
    /// keeps it, and drawn it is a row of nothing but its copy button that also cuts the commands on either side of
    /// it into separate groups. One that asks or shows something is a reply however short (Android `silent`).
    static func silent(_ item: TimelineItem) -> Bool {
        guard item.kind == "agentMessage", item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              item.raw["questions"].array.isEmpty else { return false }
        return !item.raw["content"].array.contains { part in
            let type = part["type"].string
            guard !type.isEmpty else { return false }
            return !type.localizedCaseInsensitiveContains("text")
        }
    }
    static func failed(_ item: TimelineItem) -> Bool {
        ["failed", "errored", "error", "declined", "rejected", "interrupted", "cancelled", "canceled"].contains(item.raw["status"].string.lowercased()) ||
        ["error", "turn/error", "thread/error", "turn/failed"].contains(item.kind) || item.raw["result"]["isError"].bool ||
        (item.kind == "commandExecution" && !item.raw["exitCode"].isNull && item.raw["exitCode"].int != 0)
    }
    private static func unresolvedRequest(_ item: TimelineItem, answered: Set<String>) -> Bool {
        guard attentionBoundary(item) else { return false }
        if item.kind == "agentMessage", !item.raw["questions"].array.isEmpty {
            guard item.raw["delivery"].string == "async" else { return true }
            return !item.raw["questions"].array.enumerated().allSatisfy { index, question in
                guard !question["title"].string.isEmpty,
                      let key = try? JSON.array(["request_user_input_async", .string(item.itemID), .integer(Int64(index))]).encoded() else { return false }
                return answered.contains(key)
            }
        }
        let status = item.raw["status"].string.lowercased()
        // NativeActivityPresentation treats an ended tool without an explicit
        // status as completed. Async assistant questions above need an answer.
        return !item.complete || (!status.isEmpty && !["completed", "success", "succeeded", "failed", "errored", "error", "declined", "rejected", "interrupted", "cancelled", "canceled", "shutdown"].contains(status))
    }
    private static func answeredQuestions(_ items: [TimelineItem]) -> Set<String> {
        let open = "<send_user_message_question_reply>", close = "</send_user_message_question_reply>"
        return Set(items.filter { $0.kind == "userMessage" }.flatMap { item -> [String] in
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.hasPrefix(open), text.hasSuffix(close), text.count >= open.count + close.count,
                  let value = try? JSONDecoder().decode(JSON.self, from: Data(text.dropFirst(open.count).dropLast(close.count).utf8)) else { return [] }
            let entries: [JSON]
            if case .array(let array) = value { entries = array } else { entries = [value] }
            return entries.compactMap { entry in
                guard case .string(let answer) = entry["answer"], !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return entry["questionItemId"].optionalString
            }
        })
    }
    private static func agentNeedsAttention(_ items: [TimelineItem]) -> Bool {
        var states: [String: String] = [:]
        for item in items {
            if item.kind == "collabAgentToolCall" {
                for (id, state) in item.raw["agentsStates"].object { states[id] = state["status"].string.lowercased() }
            } else if item.kind == "subAgentActivity", let id = item.raw["agentThreadId"].optionalString {
                states[id] = item.raw["kind"].string.lowercased()
            }
        }
        return states.values.contains { ["waiting", "pending", "waitingonapproval", "waitingonuserinput"].contains($0) }
    }
    private static func duration(_ milliseconds: Int64) -> String {
        let seconds = max(0, milliseconds) / 1000
        if seconds >= 3600 { return "\(seconds / 3600) 小时 \(seconds / 60 % 60) 分" }
        if seconds >= 60 { return "\(seconds / 60) 分 \(seconds % 60) 秒" }
        return "\(seconds) 秒"
    }
    static func isActivity(_ item: TimelineItem) -> Bool {
        !["userMessage", "agentMessage", "plan", "reasoning", "contextCompaction", "error", "turn/error", "thread/error", "turn/failed", "collabAgentToolCall", "subAgentActivity"].contains(item.kind) && !attentionBoundary(item) &&
        !item.isViewedGallery
    }
    static func attentionBoundary(_ item: TimelineItem) -> Bool {
        let raw = item.raw
        return ["pending", "waiting", "waitingonapproval", "waitingonuserinput", "interrupted", "cancelled", "canceled"].contains(raw["status"].string.lowercased()) ||
            !raw["questions"].array.isEmpty || !raw["params"]["questions"].array.isEmpty ||
            [item.kind, raw["method"].string].contains { $0.localizedCaseInsensitiveContains("approval") || $0.localizedCaseInsensitiveContains("requestUserInput") } ||
            [raw["tool"].string, raw["name"].string].contains { ["request_user_input", "requestUserInput", "send_user_message"].contains($0.components(separatedBy: ".").last ?? "") }
    }
    static func rows(_ items: [TimelineItem]) -> [ConversationRow] {
        var rows: [ConversationRow] = []
        for item in items {
            if isActivity(item), let previous = rows.last, previous.activity, previous.items[0].turnID == item.turnID {
                rows[rows.count - 1].items.append(item)
            } else { rows.append(ConversationRow(items: [item])) }
        }
        return rows
    }
    static func anchor(_ id: String, in rows: [ConversationRow]) -> String {
        if rows.contains(where: { $0.id == id }) { return id }
        return rows.first { $0.items.contains { $0.id == id } }?.id ?? id
    }
    static func computerStep(_ item: TimelineItem) -> Bool {
        guard item.kind == "mcpToolCall" else { return false }
        return [item.raw["server"].string, item.raw["tool"].string, item.raw["pluginId"].string].contains {
            $0.contains("cua") || $0.contains("computer-use") || $0.contains("computer_use")
        }
    }
    static func icon(_ item: TimelineItem) -> String {
        if let label = CodexAppActivity.label(item) { return label.icon }
        if computerStep(item) {
            let browser = item.raw["result"]["_meta"]["codex/browserUse"]
            return !browser.isNull && browser != false ? "PointerFrame" : "Computer"
        }
        switch item.kind {
        case "commandExecution": return "Terminal"
        case "fileChange": return "Edit"
        case "reasoning": return "Sparkle"
        case "webSearch": return "Globe"
        case "imageView", "imageGeneration": return "Image"
        case "collabAgentToolCall", "subAgentActivity": return "Users"
        case "contextCompaction": return "FoldVertical"
        default: return "Wrench"
        }
    }
    static func title(_ item: TimelineItem) -> String {
        if let label = CodexAppActivity.label(item) { return label.text }
        if computerStep(item) { return item.raw["arguments"]["title"].optionalString ?? "操作电脑" }
        return item.activityTitle
    }
    static func title(_ items: [TimelineItem]) -> String {
        if items.allSatisfy(computerStep), let last = items.last { return title(last) }
        if items.count == 1, let first = items.first { return title(first) }
        return items.contains { !$0.complete } ? "正在处理 · \(items.count) 个步骤" : "查看 \(items.count) 个步骤"
    }
    static func answer(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?m)^::browser-complete\{[^\n]*\}\s*$"#, with: "", options: .regularExpression)
    }
}
