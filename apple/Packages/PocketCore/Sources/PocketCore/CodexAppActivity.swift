import Foundation

/// Android `NativeActivityPresentation.codexAppLabel` / `state`: what a native Codex app call is doing, read from
/// its identity and its reader-facing status only. Arguments never become labels except the Up Next status text,
/// which is shown verbatim.
public enum CodexAppActivity {
    public enum State: Sendable { case running, completed, failed, waiting, interrupted, unknown }

    public struct Label: Equatable, Sendable {
        public var text: String
        public var icon: String
        public var verbatim: Bool
        public init(text: String, icon: String, verbatim: Bool = false) { self.text = text; self.icon = icon; self.verbatim = verbatim }
    }

    public static func status(_ value: String) -> State {
        switch value.lowercased() {
        case "inprogress", "in_progress", "running", "started": return .running
        case "completed", "success", "succeeded": return .completed
        case "failed", "errored", "error", "declined", "rejected": return .failed
        case "pending", "pendinginit", "waiting", "waitingonapproval", "waitingonuserinput": return .waiting
        case "interrupted", "cancelled", "canceled", "shutdown": return .interrupted
        default: return .unknown
        }
    }

    public static func state(_ item: TimelineItem, completedTurn: Bool = false) -> State {
        let raw = item.raw
        let exit = raw["exitCode"].isNull ? nil : raw["exitCode"].int
        if ConversationRecaps.stoppedByReader(item) && (item.complete || exit != nil) { return .interrupted }
        if (item.kind == "commandExecution" && exit != nil && exit != 0) ||
            (item.kind == "dynamicToolCall" && raw["success"].isNull == false && raw["success"].bool == false) ||
            raw["result"]["isError"].bool || !raw["error"]["message"].string.isEmpty ||
            (item.kind == "imageGeneration" && !raw["failure"].isNull) { return .failed }
        let native = raw["status"].string
        if !native.isEmpty {
            let parsed = status(native)
            return completedTurn && (parsed == .running || parsed == .waiting) ? .unknown : parsed
        }
        if item.kind == "subAgentActivity" { return status(raw["kind"].string) }
        if item.kind == "functionCallOutput", case .string = raw["output"] { return .completed }
        if case .array = raw["output"], item.kind == "functionCallOutput" { return .completed }
        if item.complete { return .completed }
        if completedTurn { return .unknown }
        return .unknown
    }

    private static func toolArguments(_ raw: JSON) -> JSON {
        let given = raw["arguments"]
        if case .object = given { return given }
        if case .string(let text) = given, let value = try? JSON(text: text), case .object = value { return value }
        return .object([:])
    }

    private static func option(_ arguments: JSON, _ key: String) -> Bool? {
        if case .bool(let value) = arguments[key] { return value }
        return nil
    }

    /// The native tool name when the call belongs to Codex's own app surface, nil for every other tool.
    private static func appName(_ item: TimelineItem) -> String? {
        guard ["mcpToolCall", "dynamicToolCall", "functionCallOutput"].contains(item.kind) else { return nil }
        let raw = item.raw
        let namespace = raw["server"].string.isEmpty ? raw["namespace"].string : raw["server"].string
        let tool = raw["tool"].string.isEmpty ? raw["name"].string : raw["tool"].string
        func strip(_ value: String) -> String {
            var name = value
            if name.hasPrefix("codex_app.") { name.removeFirst("codex_app.".count) }
            if name.hasPrefix("mcp__codex_app__") { name.removeFirst("mcp__codex_app__".count) }
            return name
        }
        if namespace == "codex_app" { return strip(tool) }
        if namespace.isEmpty || namespace == "functions" {
            return tool.hasPrefix("codex_app.") || tool.hasPrefix("mcp__codex_app__") ? strip(tool) : nil
        }
        return nil
    }

    public static func label(_ item: TimelineItem, state current: State? = nil) -> Label? {
        guard let name = appName(item) else { return nil }
        let raw = item.raw
        let state = current ?? state(item)
        let arguments = toolArguments(raw)
        // Only the reader-facing status is a label. Never substitute history_summary for a cleared status.
        if name == "update_up_next" {
            let message = (arguments["status"].optionalString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !message.isEmpty && (state == .running || state == .completed) {
                return Label(text: message, icon: "UpNext", verbatim: true)
            }
        }
        // Read only the direction of known toggles. Paths, prompts, IDs and other arguments never become labels.
        let action: String
        switch name {
        case "update_up_next": action = "更新下一步"
        case "list_threads": action = "列出聊天"
        case "list_archived_threads": action = "列出已归档聊天"
        case "read_thread": action = "读取聊天"
        case "list_projects": action = "列出项目"
        case "list_attachments": action = "列出附件"
        case "read_thread_terminal": action = "读取终端"
        case "set_thread_title": action = "重命名聊天"
        case "set_thread_archived": action = option(arguments, "archived").map { $0 ? "归档聊天" : "恢复聊天" } ?? "更新聊天归档状态"
        case "set_thread_pinned": action = option(arguments, "pinned").map { $0 ? "置顶聊天" : "取消置顶聊天" } ?? "更新聊天置顶状态"
        case "set_thread_read_state": action = option(arguments, "read").map { $0 ? "将聊天标为已读" : "将聊天标为未读" } ?? "更新聊天阅读状态"
        case "navigate_to_codex_page": action = "打开聊天"
        case "delete_thread": action = "删除聊天"
        case "move_thread_to_project": action = "调整聊天所属项目"
        case "create_attachment": action = "添加附件"
        case "remove_attachment": action = "移除附件"
        case "check_app_update": action = "检查应用更新"
        // A wait can return on a timeout; completion describes the progress check, not the watched work.
        case "wait_threads": action = "检查聊天进度"
        case "update_sidebar_preferences": action = "调整侧栏设置"
        default: return nil
        }
        let text: String
        switch state {
        case .running: text = "正在" + action
        case .completed: text = "已" + action
        case .failed: text = action + "失败"
        case .waiting: text = "等待" + action
        case .interrupted:
            let native = raw["status"].string.lowercased()
            text = action + " · " + (["cancelled", "canceled"].contains(native) ? "已取消" : "已中断")
        case .unknown: text = action
        }
        return Label(text: text, icon: "UpNext")
    }
}
