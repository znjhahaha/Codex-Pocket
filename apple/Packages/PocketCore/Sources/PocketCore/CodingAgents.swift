import Foundation

/// CodingAgents.kt: the other coding agents a computer hosts beside Codex, the modes one of their conversations works
/// in, and the names people call them.
public enum CodingAgents {
    /// Said by a helper that hosts other coding agents, and by this phone in its hello: one that does not is told of none.
    public static let capability = "agents.v1"
    /// The agent of a runtime or a conversation that names none.
    public static let codex = "codex"
    /// A `codex/event` of another agent's runtime: the modes of one of its conversations, after any change of them.
    public static let modeUpdated = "thread/agentMode/updated"

    private static let knownNames: [String: String] = [
        codex: "Codex", "claude": "Claude Code", "gemini": "Gemini CLI", "opencode": "OpenCode", "qwen": "Qwen Code",
        "copilot": "GitHub Copilot", "cursor": "Cursor Agent", "goose": "Goose", "kiro": "Kiro", "antigravity": "Antigravity",
        "kimi": "Kimi", "cline": "Cline", "auggie": "Auggie",
    ]

    /// An agent as people call it: the computer's name for it, else the known one, else its id. A name is data and is
    /// shown untranslated.
    public static func displayName(_ id: String, given: String? = nil) -> String {
        if let given = given?.trimmingCharacters(in: .whitespacesAndNewlines), !given.isEmpty { return given }
        if let known = knownNames[id] { return known }
        return id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Codex" : id
    }

    /// A mode in which the agent acts without asking first, so that nothing reaches the phone to approve: Claude Code's
    /// `bypassPermissions`, and any whose id or name says "bypass" or "yolo". It is said, never refused.
    public static func modeSkipsConfirmation(id: String?, name: String? = nil) -> Bool {
        [id, name].compactMap { $0 }.contains { value in
            value.range(of: "bypass", options: .caseInsensitive) != nil || value.range(of: "yolo", options: .caseInsensitive) != nil
        }
    }
}

/// A coding agent the computer can run beside Codex (`agents/list`); Codex itself is never in that list.
/// These are not the sub-agents of a conversation.
public struct AgentInfo: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var installed: Bool
    public var online: Bool
    public var runtimeId: String?
    public var configStoreId: String?
    public var reason: String?
    public var detail: String?

    public init(id: String, name: String, installed: Bool, online: Bool, runtimeId: String? = nil, configStoreId: String? = nil,
                reason: String? = nil, detail: String? = nil) {
        self.id = id; self.name = name; self.installed = installed; self.online = online
        self.runtimeId = runtimeId; self.configStoreId = configStoreId; self.reason = reason; self.detail = detail
    }

    public init?(json: JSON) {
        let id = json["id"].string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id != CodingAgents.codex else { return nil }
        func text(_ key: String) -> String? { json[key].optionalString }
        self.init(id: id, name: CodingAgents.displayName(id, given: text("name")), installed: json["installed"].bool, online: json["online"].bool,
                  runtimeId: text("runtimeId"), configStoreId: text("configStoreId"), reason: text("reason"), detail: text("detail"))
    }

    public static func list(_ raw: JSON) -> [AgentInfo] {
        raw.array.compactMap { AgentInfo(json: $0) }
    }
}

/// One way of working an agent offers for a conversation: how far it goes before it asks (Claude Code calls them
/// permission modes; other agents have their own). Its name and what it says of itself are the agent's, shown as given.
public struct AgentMode: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var description: String

    public init(id: String, name: String, description: String = "") { self.id = id; self.name = name; self.description = description }
    public var skipsConfirmation: Bool { CodingAgents.modeSkipsConfirmation(id: id, name: name) }
}

/// The modes of one conversation with another agent and the one in force: `agentModes` of a `thread` (`thread/start`,
/// `thread/resume`, `thread/read`) and of `thread/agentMode/updated`. An agent that offers none says nothing, and has none.
public struct AgentModes: Codable, Hashable, Sendable {
    public var current: String?
    public var available: [AgentMode]

    public init(current: String?, available: [AgentMode]) { self.current = current; self.available = available }
    public var currentMode: AgentMode? { available.first { $0.id == current } }

    public init?(raw: JSON) {
        guard case .object = raw else { return nil }
        var seen = Set<String>()
        var available: [AgentMode] = []
        for item in raw["available"].array {
            guard case .object = item else { continue }
            let id = item["id"].string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            let name = item["name"].string.trimmingCharacters(in: .whitespacesAndNewlines)
            available.append(AgentMode(id: id, name: name.isEmpty ? id : name,
                                       description: item["description"].string.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        if available.isEmpty { return nil }
        let said = raw["current"].string
        self.init(current: available.contains { $0.id == said } ? said : nil, available: available)
    }
}

extension Runtime {
    /// Whose runtime this is: Codex's, or another agent the helper hosts, with the name the computer gives it.
    public var agent: String {
        let value = raw["agent"].string.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? CodingAgents.codex : value
    }
    public var agentName: String? { raw["agentName"].string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : raw["agentName"].string.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var isCodex: Bool { agent == CodingAgents.codex }
    /// Another agent's runtime that can be told which of its modes a conversation works in.
    public var supportsAgentMode: Bool { field("agentMode", method: "thread/settings/update") }
}

extension Dictionary where Key == ThreadKey, Value == AgentModes {
    /// These, with what `chat` was just said to offer: nothing for one of Codex's, nothing where its agent offers none.
    public func holding(_ chat: Chat, _ modes: AgentModes?) -> [ThreadKey: AgentModes] {
        var next = self
        if let modes, !chat.isCodex { next[chat.key] = modes } else { next.removeValue(forKey: chat.key) }
        return next
    }
}
