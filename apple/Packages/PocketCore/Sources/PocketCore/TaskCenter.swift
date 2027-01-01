import Foundation

/// TaskCenter.kt: the lanes and cards of the task center, read from what the phone already knows.
/// Pure presentation: the view supplies the per-chat status and the cached timelines.
public enum TaskCenter {
    public enum Lane: Int, CaseIterable, Sendable {
        case pending, active, review, following, done
        public var title: String {
            switch self {
            case .pending: return "需要你处理"
            case .active: return "正在进行"
            case .review: return "等待验收"
            case .following: return "跟进中"
            case .done: return "已完成"
            }
        }
    }

    public struct PlanStep: Equatable, Sendable {
        public var text: String
        public var status: String
        public init(text: String, status: String) { self.text = text; self.status = status }
    }

    public struct PresentedPlan: Equatable, Sendable {
        public var explanation: String
        public var steps: [PlanStep]
        public var completed: Int { steps.filter { $0.status == "completed" }.count }
        public var activeStep: PlanStep? { steps.first { $0.status == "inProgress" } }
        public init(explanation: String, steps: [PlanStep]) { self.explanation = explanation; self.steps = steps }
    }

    public struct Row: Identifiable, Sendable {
        public var lane: Lane
        public var chat: Chat?
        public var follow: Follow?
        public var action: String
        public var done: Int
        public var total: Int
        public var id: String { follow?.id ?? chat?.key.encoded ?? "" }
        public var cwd: String { follow?.project ?? chat?.cwd ?? "" }
        public var title: String { follow?.title ?? chat?.title ?? "" }
        public init(lane: Lane, chat: Chat?, follow: Follow?, action: String, done: Int = 0, total: Int = 0) {
            self.lane = lane; self.chat = chat; self.follow = follow; self.action = action; self.done = done; self.total = total
        }
    }

    /// A native plan snapshot (`turn/plan/updated`). Arbitrary tool text never becomes a plan, and a missing status is never guessed.
    public static func plan(_ raw: JSON) -> PresentedPlan? {
        let params = raw["params"]
        guard case .array(let steps) = params["plan"] else { return nil }
        var parsed: [PlanStep] = []
        for step in steps {
            guard case .object = step, case .string(let text) = step["step"], case .string(let status) = step["status"] else { return nil }
            parsed.append(PlanStep(text: text, status: status == "in_progress" ? "inProgress" : status))
        }
        return PresentedPlan(explanation: params["explanation"].string, steps: parsed)
    }

    /// NativeActivityPresentation.describe(...).title for the four work kinds a running turn reports: the command being run,
    /// the computer step's title or the tool's name. Files and web searches have no title of their own.
    public static func describe(_ item: TimelineItem) -> String {
        let raw = item.raw
        switch item.kind {
        case "commandExecution":
            let command = raw["command"].string
            if !command.isEmpty { return command }
            return raw.object.isEmpty ? String(item.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? "") : ""
        case "mcpToolCall", "dynamicToolCall", "functionCallOutput":
            if let title = computerStepTitle(item) { return title }
            let action = raw["appContext"]["actionName"].string
            if !action.isEmpty { return action }
            let tool = raw["tool"].string
            return tool.isEmpty ? raw["name"].string : tool
        default:
            return ""
        }
    }

    private static func computerStepTitle(_ item: TimelineItem) -> String? {
        let raw = item.raw
        var server = raw["server"].string.isEmpty ? raw["namespace"].string : raw["server"].string
        if server.hasPrefix("mcp__") { server.removeFirst("mcp__".count) }
        let plugin = raw["pluginId"].string
        guard server == "cua_repl" || plugin.hasPrefix("unified-computer-use@") || plugin.hasPrefix("computer-use@") else { return nil }
        let given = raw["arguments"]
        var arguments = JSON.object([:])
        if case .object = given { arguments = given }
        else if case .string(let text) = given, let value = try? JSON(text: text), case .object = value { arguments = value }
        let title = arguments["title"].string.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return String(title.prefix(80))
    }

    /// Hook requests are not decisions the reader makes; they are never shown as waiting for an answer.
    public static func isHook(_ method: String) -> Bool {
        let hooks: Set<String> = ["hook", "hooks", "hookprompt", "hookstarted", "hookcompleted", "hook_started", "hook_completed", "hook_prompt"]
        return !hooks.isDisjoint(with: method.lowercased().split(separator: "/").map(String.init))
    }

    /// HomeState.kt `homeChatStatus`: what a conversation's directory row and task card say about it right now.
    /// `online` already includes the chat's runtime being online; `selected` is whether this conversation is open,
    /// `activeTurn` whether its open timeline has a running turn, `approval` whether it waits for the reader's decision
    /// and `blockingCommand` whether an unresolved command of this conversation blocks a new send.
    public static func homeStatus(chat: Chat, approval: Bool, blockingCommand: Bool, online: Bool, selected: Bool, activeTurn: Bool) -> String {
        if approval { return "pending" }
        if blockingCommand { return "unknown" }
        let stored = chat.raw["status"]["type"].optionalString ?? chat.raw["status"].string
        let native = online && selected ? (activeTurn ? "inProgress" : stored) : stored
        let lower = native.lowercased()
        let normalized: String
        switch lower {
        case "inprogress", "in_progress", "running", "active": normalized = "inProgress"
        case "pending", "waiting", "waitingonapproval", "waitingonuserinput": normalized = "pending"
        case "failed", "systemerror": normalized = "failed"
        case "completed", "interrupted", "unknown", "idle", "notloaded": normalized = lower
        default: normalized = "idle"
        }
        if online || ["failed", "pending", "unknown"].contains(normalized) { return normalized }
        return normalized == "inProgress" ? "lastRunning" : "offline"
    }

    /// The rows of the task center: conversations needing the reader or running now first, then every followed task
    /// not already represented by its running conversation, ordered by lane.
    public static func rows(follows: [Follow], chats: [Chat], computerID: String, selected: ThreadKey?, timeline: Timeline?,
                            cached: (ThreadKey) -> Timeline?, approvals: [PendingApproval], status: (Chat) -> String) -> [Row] {
        var rows: [Row] = []
        var remaining = follows.filter { $0.thread.computer == computerID }
        let byKey = Dictionary(chats.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        for chat in chats {
            let state = status(chat)
            guard state == "pending" || state == "inProgress" else { continue }
            let view = selected == chat.key ? timeline : cached(chat.key)
            let active = view?.activeTurn
            let pending = state == "pending"
            let approval = approvals.first { $0.runtimeID == chat.runtimeID && $0.threadID == chat.key.thread }
            let turn = approval?.params["turnId"].optionalString ?? active
            var followed: Follow?
            if let index = remaining.firstIndex(where: { $0.thread == chat.key && $0.turns.last == turn && !$0.ended }) {
                followed = remaining.remove(at: index)
            }
            let items = (view?.items ?? []).filter { $0.turnID == turn }
            var presented: PresentedPlan?
            if let turn, let snapshot = view?.plans[turn] { presented = plan(snapshot) }
            if presented == nil, let last = items.last(where: { $0.kind == "turn/plan/updated" }) { presented = plan(last.raw) }
            let action: String
            if pending {
                action = approval != nil && !(approval?.method.contains("UserInput") ?? false) ? "等待审批" : "等待回答"
            } else if let step = presented?.activeStep {
                action = step.text
            } else if let label = items.reversed().compactMap({ item -> String? in
                guard let label = CodexAppActivity.label(item, state: CodexAppActivity.state(item)), label.icon == "UpNext" else { return nil }
                return label.text
            }).first {
                action = label
            } else if let running = items.last(where: { !$0.complete && ["commandExecution", "fileChange", "mcpToolCall", "webSearch"].contains($0.kind) }),
                      !describe(running).isEmpty {
                action = describe(running)
            } else {
                action = "运行中"
            }
            rows.append(Row(lane: pending ? .pending : .active, chat: chat, follow: followed, action: action,
                            done: presented?.completed ?? 0, total: presented?.steps.count ?? 0))
        }
        for task in remaining {
            let lane: Lane = task.accepted ? .done : task.ended ? .review : .following
            rows.append(Row(lane: lane, chat: byKey[task.thread], follow: task, action: ""))
        }
        return rows.enumerated().sorted { ($0.element.lane.rawValue, $0.offset) < ($1.element.lane.rawValue, $1.offset) }.map(\.element)
    }
}
