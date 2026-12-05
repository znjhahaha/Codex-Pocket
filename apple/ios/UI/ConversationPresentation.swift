import Foundation
import PocketCore

struct ConversationRow: Identifiable {
    var items: [TimelineItem]
    var id: String { items[0].id }
    var activity: Bool { ConversationPresentation.isActivity(items[0]) }
    var top: CGFloat { items[0].kind == "userMessage" ? 16 : items[0].kind == "agentMessage" ? 10 : 2 }
}

/// Only contiguous activity is grouped. Terminal success is not inferred from
/// Timeline.completedTurns, which also contains failed and interrupted turns.
enum ConversationPresentation {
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
        rows.first { $0.items.contains { $0.id == id } }?.id ?? id
    }
    static func computerStep(_ item: TimelineItem) -> Bool {
        guard item.kind == "mcpToolCall" else { return false }
        return [item.raw["server"].string, item.raw["tool"].string, item.raw["pluginId"].string].contains {
            $0.contains("cua") || $0.contains("computer-use") || $0.contains("computer_use")
        }
    }
    static func icon(_ item: TimelineItem) -> String {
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
