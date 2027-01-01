import Foundation

/// Collab.kt: conversations that hand work on to another agent or give it a task, the agents' own slash commands,
/// and what Pocket puts ahead of a message that begins a conversation another one led to.
public enum Collab {
    /// Said by a helper that links conversations: one handed on to another agent, or given a task by another.
    public static let capability = "collab.v1"
    /// A notification of the helper's own: a link as it now stands (`params.link`).
    public static let changed = "collab/changed"
    /// A `codex/event` of another agent's runtime: what one of its conversations takes after a slash.
    public static let agentCommandsUpdated = "thread/agentCommands/updated"
    /// Said by a helper that can stop an agent's background program.
    public static let agentStopCapability = "agents/stop"
    public static let contextOpen = "<pocket-context"
    public static let contextClose = "</pocket-context>"
}

/// A command an agent's session takes after a slash, as the agent lists it (`agentCommands` of a `thread`, and
/// `thread/agentCommands/updated`). Its name and what it says of itself are the agent's, shown as given; `hint` is what
/// it wants after its name, where it wants anything.
public struct AgentCommand: Codable, Hashable, Identifiable, Sendable {
    public var name: String
    public var description: String
    public var hint: String?
    public var id: String { name }

    public init(name: String, description: String = "", hint: String? = nil) {
        self.name = name; self.description = description; self.hint = hint
    }

    public static func list(_ raw: JSON) -> [AgentCommand] {
        var seen = Set<String>()
        var commands: [AgentCommand] = []
        for item in raw.array {
            guard case .object = item else { continue }
            var name = item["name"].string.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.hasPrefix("/") { name.removeFirst() }
            guard !name.isEmpty, name.count <= 64, !name.contains(where: { $0.isWhitespace }), seen.insert(name).inserted else { continue }
            let hint = item["hint"].string.trimmingCharacters(in: .whitespacesAndNewlines)
            commands.append(AgentCommand(name: name, description: item["description"].string.trimmingCharacters(in: .whitespacesAndNewlines),
                                         hint: hint.isEmpty ? nil : hint))
        }
        return commands
    }
}

extension Dictionary where Key == ThreadKey, Value == [AgentCommand] {
    /// These, with what `chat` was just said to take: nothing for one of Codex's, nothing where its agent lists none.
    public func holding(_ chat: Chat, _ commands: [AgentCommand]) -> [ThreadKey: [AgentCommand]] {
        var next = self
        if commands.isEmpty || chat.isCodex { next.removeValue(forKey: chat.key) } else { next[chat.key] = commands }
        return next
    }
}

/// One end of a link: a conversation, whose it is (`codex` or another agent's id), and what the two are called.
public struct CollabEnd: Codable, Hashable, Sendable {
    public var store: String
    public var thread: String
    public var agent: String
    public var name: String
    public var title: String

    public init(store: String, thread: String, agent: String, name: String, title: String) {
        self.store = store; self.thread = thread; self.agent = agent; self.name = name; self.title = title
    }

    public init(json: JSON) {
        let agent = json["agent"].string.isEmpty ? CodingAgents.codex : json["agent"].string
        let name = json["name"].string.isEmpty ? CodingAgents.displayName(json["agent"].string) : json["name"].string
        self.init(store: json["store"].string, thread: json["thread"].string, agent: agent, name: name, title: json["title"].string)
    }

    /// False while the conversation at this end has not been begun.
    public var begun: Bool { !thread.isEmpty && !store.isEmpty }
    public func key(_ computerID: String) -> ThreadKey { ThreadKey(computer: computerID, store: store, thread: thread) }
    public func isOf(_ chat: Chat?) -> Bool {
        guard let chat, begun else { return false }
        return chat.key.thread == thread && chat.key.store == store
    }
}

/// Two conversations that work together, as the computer keeps them. `handoff`: `to` goes on with the work of `from`.
/// `delegate`: `to` does a task for `from`, given by its reader (`by` is `user`) or by its agent itself (`agent`).
/// `status` is how the far end stands: `starting`, `running`, `waiting` (on the reader), `completed`, `failed`,
/// `interrupted`; `result` is what its turn ended on, and `error` why it could not be begun, as a refusal's code.
public struct CollabLink: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var kind: String
    public var by: String
    public var from: CollabEnd
    public var to: CollabEnd
    public var note: String
    public var status: String
    public var turn: String?
    public var result: String?
    public var error: String?
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(id: String, kind: String, by: String = "user", from: CollabEnd, to: CollabEnd, note: String = "", status: String = "starting",
                turn: String? = nil, result: String? = nil, error: String? = nil, createdAt: Int64 = 0, updatedAt: Int64 = 0) {
        self.id = id; self.kind = kind; self.by = by; self.from = from; self.to = to; self.note = note; self.status = status
        self.turn = turn; self.result = result; self.error = error; self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    public var handoff: Bool { kind == "handoff" }
    public var underWay: Bool { ["starting", "running", "waiting"].contains(status) }

    public init?(raw: JSON) {
        guard case .object = raw else { return nil }
        let id = raw["id"].string
        guard !id.isEmpty else { return nil }
        let kind = raw["kind"].string
        guard kind == "handoff" || kind == "delegate" else { return nil }
        func text(_ key: String) -> String? { raw[key].optionalString }
        self.init(id: id, kind: kind, by: raw["by"].optionalString ?? "user", from: CollabEnd(json: raw["from"]), to: CollabEnd(json: raw["to"]),
                  note: raw["note"].string, status: raw["status"].optionalString ?? "starting", turn: text("turn"), result: text("result"),
                  error: text("error"), createdAt: raw["createdAt"].int, updatedAt: raw["updatedAt"].int)
    }

    public static func list(_ raw: JSON) -> [CollabLink] {
        var seen = Set<String>()
        return raw.array.compactMap { CollabLink(raw: $0) }.filter { seen.insert($0.id).inserted }
    }
}

extension Array where Element == CollabLink {
    /// These with `link` as it now stands, in the order they were begun. A link never goes back to being about to
    /// start: the notice of its start may reach the phone after the answer that says it has begun, and is then older news.
    public func holding(_ link: CollabLink) -> [CollabLink] {
        guard let known = first(where: { $0.id == link.id }) else { return self + [link] }
        if link.status == "starting" && known.status != "starting" { return self }
        return map { $0.id == link.id ? link : $0 }
    }
}

/// What Pocket put ahead of the message that begins a conversation another one led to: who it comes from (`from`, the
/// agent `agent`), what that conversation is called, and what was carried over. It is context for the agent, not the
/// reader's words, and is shown as where the conversation comes from.
public struct PocketContext: Hashable, Sendable {
    public var kind: String
    public var from: String
    public var agent: String
    public var title: String
    public var body: String
    /// In a team (`team`): which message of the reader's this was begun by, who asked (`user`, `lead`, a member), and which member it is for.
    public var dispatch: String
    public var by: String
    public var member: String
    /// In a team: the chain this belongs to and how deep in it, what is asked for (`review`, or `conclude` of the lead), and whose work a review is of.
    public var chain: String
    public var depth: Int
    public var intent: String
    public var of: String

    public init(kind: String, from: String, agent: String, title: String, body: String, dispatch: String = "", by: String = "", member: String = "",
                chain: String = "", depth: Int = 0, intent: String = "", of: String = "") {
        self.kind = kind; self.from = from; self.agent = agent; self.title = title; self.body = body
        self.dispatch = dispatch; self.by = by; self.member = member; self.chain = chain; self.depth = depth; self.intent = intent; self.of = of
    }

    /// The turn Pocket begins for a team's lead once the members it started have finished: nobody's words.
    public static let open = Collab.contextOpen
    public static let close = Collab.contextClose

    /// The turn Pocket begins for a team's lead once the members it started have finished: nobody's words.
    public var concludes: Bool { team && intent == "conclude" }
    public var handoff: Bool { kind == "handoff" }
    public var task: Bool { kind == "task" }
    public var team: Bool { kind == "team" }

    /// The context a message is led by and the message without it; nil where it is led by none.
    public static func split(_ text: String) -> (PocketContext, String)? {
        let trimmed = String(text.drop { $0.isWhitespace })
        guard trimmed.hasPrefix(open), let head = trimmed.firstIndex(of: ">"), let end = trimmed.range(of: close),
              end.lowerBound > head else { return nil }
        let attributes = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: open.count)..<head])
        var said: [String: String] = [:]
        if let regex = try? NSRegularExpression(pattern: "(\\w+)=\"([^\"]*)\"") {
            let source = attributes as NSString
            for match in regex.matches(in: attributes, range: NSRange(location: 0, length: source.length)) {
                said[source.substring(with: match.range(at: 1))] = source.substring(with: match.range(at: 2))
            }
        }
        let body = String(trimmed[trimmed.index(after: head)..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let context = PocketContext(kind: said["kind"] ?? "", from: said["from"] ?? "",
                                    agent: (said["agent"] ?? "").isEmpty ? CodingAgents.codex : (said["agent"] ?? ""),
                                    title: said["title"] ?? "", body: body, dispatch: said["dispatch"] ?? "", by: said["by"] ?? "",
                                    member: said["member"] ?? "", chain: said["chain"] ?? "", depth: Int(said["depth"] ?? "") ?? 0,
                                    intent: said["intent"] ?? "", of: said["of"] ?? "")
        return (context, String(trimmed[end.upperBound...].drop { $0.isWhitespace }))
    }

    /// `text` without the context Pocket put ahead of it.
    public static func strip(_ text: String) -> String { split(text)?.1 ?? text }
}

/// What is said after an agent's background program was asked to stop. An agent's name is shown as given.
public enum AgentStopNotice {
    public static func stopped(_ name: String) -> String { "已停止 \(name) 的后台；再发消息时会重新启动" }
    public static func busy(_ name: String) -> String { "\(name) 正在工作，等这一轮结束后再停" }
    public static func failed(_ name: String) -> String { "没能停止 \(name) 的后台" }
}
