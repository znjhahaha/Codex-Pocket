import Foundation

/// Team.kt: teams kept in a conversation — a lead, the members it works with, the rules of how far they work by
/// themselves, what each member is at, what was not started, and what the lead proposes.
public enum Team {
    /// The computer keeps teams in conversations (`team/list`, `team/save`, `team/send`, `team/stop`, `team/changed`).
    public static let capability = "team.v1"
    /// The computer also keeps a team's rules and what was not started, tells what each member is at, and takes more
    /// from a phone (`team/retry`, `team/unqueue`, `team/reset`, `team/held`).
    public static let opsCapability = "team.v2"
    /// The member's own catalog, and per-turn model selection even in a conversation already begun.
    public static let modelsCapability = "team/models"
    /// The lead also sums up what the reader asked of members directly and is told whom the reader stopped; it
    /// proposes members (`proposed`, `team/proposal`), and what it asks again of a member the reader stopped is held.
    public static let proposalsCapability = "team.v3"
    public static let changed = "team/changed"
    public static let templatesChanged = "team/templates/changed"

    static let reviewWords = ["评审", "审阅", "审查", "review"]

    /// Whether what the reader said to members is still on its way: some member it was for has it waiting, is at work
    /// on it, or has had a turn end since (which tells of it, or will once read). Stopped before any turn of it, or
    /// taken out of what waits, it never will be, and it would say "正在叫" until it was too old to keep. Only a
    /// `team.v2` computer says what a member was asked and what waits for it; with an older one it stays as before.
    public static func onItsWay(_ sent: TeamOutgoing, rooms: [TeamRoom], ops: Bool) -> Bool {
        guard let dispatch = sent.dispatch else { return true }
        if !ops { return true }
        guard let room = rooms.first(where: { $0.leadStore == sent.lead.store && $0.leadThread == sent.lead.thread }) else { return true }
        return sent.members.contains { name in
            guard let member = room.member(name) else { return false }
            return member.queued.contains { $0.id == dispatch }
                || (member.asked?.id == dispatch && (member.busy || member.turns > (sent.turns[name] ?? -1)))
        }
    }
}

/// How much the computer keeps waiting for one member at work. More from the reader is refused (`team_queue_full`).
public let teamQueueLimit = 4

private func teamBlank(_ value: String) -> Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

private func teamText(_ value: JSON) -> String? { teamBlank(value.string) ? nil : value.string }

private func teamInt(_ value: JSON, _ fallback: Int) -> Int {
    switch value {
    case .integer(let v): return Int(v)
    case .unsigned(let v): return Int(v)
    case .number(let v): return Int(v)
    default: return fallback
    }
}

private func teamUnique<T>(_ items: [T], by key: (T) -> String) -> [T] {
    var seen = Set<String>()
    return items.filter { seen.insert(key($0)).inserted }
}

/// A part in a team: what it is called, the agent that plays it, and what it is to do. The name is what stands after
/// an `@`, so it is one word with nothing in it that would end an address.
public struct TeamRole: Codable, Hashable, Sendable {
    public var name: String
    public var agent: String
    public var model: String?
    public var brief: String

    public init(name: String, agent: String = CodingAgents.codex, model: String? = nil, brief: String = "") {
        self.name = name; self.agent = agent; self.model = model; self.brief = brief
    }

    public var json: JSON {
        var fields: [String: JSON] = ["name": .string(name.trimmingCharacters(in: .whitespacesAndNewlines)), "agent": .string(agent),
                                      "brief": .string(brief.trimmingCharacters(in: .whitespacesAndNewlines))]
        if let model, !teamBlank(model) { fields["model"] = .string(model) }
        return .object(fields)
    }

    public static let nameLimit = 24
    public static let briefLimit = 2000
    private static let barred = "@`\"'<>,，、：:;；()（）[]"

    public static func from(_ raw: JSON) -> TeamRole? {
        guard case .object = raw else { return nil }
        let name = raw["name"].string
        guard !teamBlank(name) else { return nil }
        let agent = raw["agent"].string
        return TeamRole(name: name, agent: teamBlank(agent) ? CodingAgents.codex : agent, model: teamText(raw["model"]), brief: raw["brief"].string)
    }

    /// Whether `name` can be a member's: the computer refuses any other, so it is said before it is asked.
    public static func validName(_ name: String) -> Bool {
        let said = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty, said.unicodeScalars.count <= nameLimit else { return false }
        for scalar in said.unicodeScalars {
            if scalar.properties.isWhitespace { return false }
            let value = scalar.value
            if value <= 0x1F || (value >= 0x7F && value <= 0x9F) { return false }
            if barred.unicodeScalars.contains(scalar) { return false }
        }
        let folded = said.lowercased()
        return folded != "lead" && folded != "user"
    }
}

/// How far a team works by itself: whether the lead may start members (`delegate`), whether members may start one
/// another (`relay`), how many steps deep work is passed on from one thing the reader said (`depth`), and whether the
/// lead is given a turn to conclude once the members it started have finished (`conclude`).
public struct TeamRules: Codable, Hashable, Sendable {
    public var delegate: Bool
    public var relay: Bool
    public var conclude: Bool
    public var depth: Int

    public init(delegate: Bool = true, relay: Bool = true, conclude: Bool = true, depth: Int = 2) {
        self.delegate = delegate; self.relay = relay; self.conclude = conclude; self.depth = depth
    }

    public var json: JSON {
        .object(["delegate": .bool(delegate), "relay": .bool(relay), "conclude": .bool(conclude),
                 "depth": .integer(Int64(min(max(depth, 1), 3)))])
    }

    public static func from(_ raw: JSON) -> TeamRules {
        guard case .object = raw else { return TeamRules() }
        func flag(_ name: String) -> Bool { if case .bool(let value) = raw[name] { return value }; return true }
        let depth = teamInt(raw["depth"], 2)
        return TeamRules(delegate: flag("delegate"), relay: flag("relay"), conclude: flag("conclude"), depth: min(max(depth, 1), 3))
    }
}

/// What a member was last started with: who asked (`user`, `lead`, a member), the words, and whether it is a review.
public struct TeamAsked: Codable, Hashable, Sendable {
    public var id: String
    public var by: String
    public var text: String
    public var at: Int64
    public var intent: String?
    public var chain: String

    public init(id: String, by: String = "user", text: String, at: Int64, intent: String? = nil, chain: String = "") {
        self.id = id; self.by = by; self.text = text; self.at = at; self.intent = intent; self.chain = chain
    }

    public var review: Bool { intent == "review" }

    public static func from(_ raw: JSON) -> TeamAsked? {
        guard case .object = raw else { return nil }
        let by = raw["by"].string
        return TeamAsked(id: raw["id"].string, by: teamBlank(by) ? "user" : by, text: raw["text"].string, at: raw["at"].int,
                         intent: teamText(raw["intent"]), chain: raw["chain"].string)
    }
}

/// A member's last answer, in brief.
public struct TeamSaid: Codable, Hashable, Sendable {
    public var text: String
    public var at: Int64
    public init(text: String, at: Int64) { self.text = text; self.at = at }
}

/// Something asked of a member that waits for it to be free.
public struct TeamQueued: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var by: String
    public var text: String
    public init(id: String, by: String = "user", text: String) { self.id = id; self.by = by; self.text = text }
}

/// Something one of the team asked of a member that was not started: work had been passed on far enough
/// (`chain_limit`), the team's rules say the lead (`delegate_off`) or members (`relay_off`) start nobody by themselves,
/// the member already had as much waiting as it can take (`queue_full`), the member could not be started or was still
/// waiting when the helper restarted (`start_failed`), or the lead, summing up, asked again a member the reader had
/// stopped (`stopped`).
public struct TeamHeld: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var by: String
    public var to: String
    public var text: String
    public var reason: String
    public init(id: String, by: String, to: String, text: String, reason: String) {
        self.id = id; self.by = by; self.to = to; self.text = text; self.reason = reason
    }
}

/// A member the team's lead would have join, and what it would ask of it first (`task`): the reader's to let join, as
/// it is or changed, or to turn down. Only one whose agent is on the computer is told of.
public struct TeamProposal: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var agent: String
    public var agentName: String
    public var model: String?
    public var brief: String
    public var task: String?

    public init(id: String, name: String, agent: String, agentName: String, model: String? = nil, brief: String, task: String? = nil) {
        self.id = id; self.name = name; self.agent = agent; self.agentName = agentName; self.model = model; self.brief = brief; self.task = task
    }

    public var role: TeamRole { TeamRole(name: name, agent: agent, model: model, brief: brief) }

    public static func from(_ raw: JSON) -> TeamProposal? {
        guard case .object = raw else { return nil }
        guard let id = teamText(raw["id"]), let name = teamText(raw["name"]) else { return nil }
        let agent = raw["agent"].string
        let said = teamBlank(agent) ? CodingAgents.codex : agent
        let given = raw["agentName"].string
        return TeamProposal(id: id, name: name, agent: said, agentName: teamBlank(given) ? CodingAgents.displayName(said) : given,
                            model: teamText(raw["model"]), brief: raw["brief"].string, task: teamText(raw["task"]))
    }
}

/// One member of a conversation's team, as the computer keeps it. Its own conversation (`store`, `thread`) is begun the
/// first time it is addressed; `status` is `idle`, `starting`, `running`, `waiting` (on the reader) or `failed`, with
/// `error` saying why it could not be started; `waiting` is how many things asked of it wait for it to be free.
public struct TeamMember: Codable, Hashable, Sendable {
    public var name: String
    public var agent: String
    public var agentName: String
    public var model: String?
    public var brief: String
    public var store: String
    public var thread: String
    public var status: String
    public var turn: String?
    public var error: String?
    public var waiting: Int
    /// What it is at, or was last: told by a computer that tells it, else unknown.
    public var asked: TeamAsked?
    public var said: TeamSaid?
    public var queued: [TeamQueued]
    public var startedAt: Int64?
    public var turns: Int

    public init(name: String, agent: String = CodingAgents.codex, agentName: String? = nil, model: String? = nil, brief: String = "",
                store: String = "", thread: String = "", status: String = "idle", turn: String? = nil, error: String? = nil, waiting: Int = 0,
                asked: TeamAsked? = nil, said: TeamSaid? = nil, queued: [TeamQueued] = [], startedAt: Int64? = nil, turns: Int = 0) {
        self.name = name; self.agent = agent; self.agentName = agentName ?? CodingAgents.displayName(agent); self.model = model; self.brief = brief
        self.store = store; self.thread = thread; self.status = status; self.turn = turn; self.error = error; self.waiting = waiting
        self.asked = asked; self.said = said; self.queued = queued; self.startedAt = startedAt; self.turns = turns
    }

    public var begun: Bool { !thread.isEmpty && !store.isEmpty }
    public var busy: Bool { ["starting", "running", "waiting"].contains(status) }
    public var role: TeamRole { TeamRole(name: name, agent: agent, model: model, brief: brief) }
    /// Whether its name or its part says it is there to review what others did.
    public var reviews: Bool {
        let first = brief.components(separatedBy: .newlines).first ?? ""
        return [name, first].contains { said in Team.reviewWords.contains { said.range(of: $0, options: .caseInsensitive) != nil } }
    }
    public func key(_ computerId: String) -> ThreadKey { ThreadKey(computer: computerId, store: store, thread: thread) }

    public static func from(_ raw: JSON) -> TeamMember? {
        guard case .object = raw else { return nil }
        let name = raw["name"].string
        guard !teamBlank(name) else { return nil }
        let agent = raw["agent"].string
        let said = teamBlank(agent) ? CodingAgents.codex : agent
        let given = raw["agentName"].string
        var answered: TeamSaid?
        if case .object(let object) = raw["said"] {
            let text = object["text"]?.string ?? ""
            if !teamBlank(text) { answered = TeamSaid(text: text, at: object["at"]?.int ?? 0) }
        }
        let queued: [TeamQueued] = raw["queued"].array.compactMap { row in
            guard case .object(let item) = row else { return nil }
            let by = item["by"]?.string ?? ""
            return TeamQueued(id: item["id"]?.string ?? "", by: teamBlank(by) ? "user" : by, text: item["text"]?.string ?? "")
        }
        let status = raw["status"].string
        let started = raw["startedAt"].int
        return TeamMember(name: name, agent: said, agentName: teamBlank(given) ? CodingAgents.displayName(said) : given, model: teamText(raw["model"]),
                          brief: raw["brief"].string, store: raw["store"].string, thread: raw["thread"].string, status: teamBlank(status) ? "idle" : status,
                          turn: teamText(raw["turn"]), error: teamText(raw["error"]), waiting: teamInt(raw["waiting"], 0), asked: TeamAsked.from(raw["asked"]),
                          said: answered, queued: queued, startedAt: started > 0 ? started : nil, turns: teamInt(raw["turns"], 0))
    }
}

/// A conversation with a team in it: the conversation itself, whose agent leads, and its members. `notice` is
/// `chain_limit` when members were not started because work had been passed on far enough without the reader.
public struct TeamRoom: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var leadStore: String
    public var leadThread: String
    public var leadAgent: String
    public var leadName: String
    public var cwd: String
    public var title: String
    public var members: [TeamMember]
    public var notice: String?
    public var updatedAt: Int64
    public var rules: TeamRules
    public var held: [TeamHeld]
    public var proposed: [TeamProposal]

    public init(id: String, leadStore: String, leadThread: String, leadAgent: String = CodingAgents.codex, leadName: String? = nil, cwd: String = "",
                title: String = "", members: [TeamMember] = [], notice: String? = nil, updatedAt: Int64 = 0, rules: TeamRules = TeamRules(),
                held: [TeamHeld] = [], proposed: [TeamProposal] = []) {
        self.id = id; self.leadStore = leadStore; self.leadThread = leadThread; self.leadAgent = leadAgent
        self.leadName = leadName ?? CodingAgents.displayName(leadAgent); self.cwd = cwd; self.title = title; self.members = members
        self.notice = notice; self.updatedAt = updatedAt; self.rules = rules; self.held = held; self.proposed = proposed
    }

    public func leads(_ chat: Chat?) -> Bool {
        guard let chat else { return false }
        return chat.key.thread == leadThread && chat.key.store == leadStore
    }
    public func member(_ name: String) -> TeamMember? { members.first { $0.name == name } }
    public var working: [TeamMember] { members.filter { $0.busy } }
    /// The members a review would be asked of, likeliest first: the ones whose name or part says they review, then the
    /// rest. Never one of `of`, whose own work it is.
    public func reviewers(of: [String] = []) -> [TeamMember] {
        let rest = members.filter { !of.contains($0.name) }
        return rest.filter { $0.reviews } + rest.filter { !$0.reviews }
    }

    public static func from(_ raw: JSON) -> TeamRoom? {
        guard case .object = raw else { return nil }
        guard let id = teamText(raw["id"]) else { return nil }
        let lead = raw["lead"].object
        let agent = lead["agent"]?.string ?? ""
        let said = teamBlank(agent) ? CodingAgents.codex : agent
        let given = lead["name"]?.string ?? ""
        let members: [TeamMember] = teamUnique(raw["members"].array.compactMap(TeamMember.from), by: { $0.name })
        let held: [TeamHeld] = raw["held"].array.compactMap { row in
            guard case .object(let item) = row else { return nil }
            let entry = TeamHeld(id: item["id"]?.string ?? "", by: item["by"]?.string ?? "", to: item["to"]?.string ?? "", text: item["text"]?.string ?? "",
                                 reason: item["reason"]?.string ?? "")
            return !teamBlank(entry.id) && !teamBlank(entry.to) ? entry : nil
        }
        return TeamRoom(id: id, leadStore: lead["store"]?.string ?? "", leadThread: lead["thread"]?.string ?? "", leadAgent: said,
                        leadName: teamBlank(given) ? CodingAgents.displayName(said) : given, cwd: raw["cwd"].string, title: raw["title"].string,
                        members: members, notice: teamText(raw["notice"]), updatedAt: raw["updatedAt"].int, rules: TeamRules.from(raw["rules"]), held: held,
                        proposed: teamUnique(raw["proposed"].array.compactMap(TeamProposal.from), by: { $0.id }))
    }

    public static func list(_ raw: JSON) -> [TeamRoom] { teamUnique(raw.array.compactMap(from), by: { $0.id }) }
}

/// A team kept to be used again, for any project or for the one at `cwd`.
public struct TeamTemplate: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var cwd: String?
    public var roles: [TeamRole]

    public init(id: String, name: String, cwd: String? = nil, roles: [TeamRole] = []) {
        self.id = id; self.name = name; self.cwd = cwd; self.roles = roles
    }

    public static func list(_ raw: JSON) -> [TeamTemplate] {
        raw.array.compactMap { row in
            guard case .object(let o) = row else { return nil }
            guard let id = teamText(o["id"] ?? .null) else { return nil }
            return TeamTemplate(id: id, name: o["name"]?.string ?? "", cwd: teamText(o["cwd"] ?? .null), roles: (o["roles"] ?? .null).array.compactMap(TeamRole.from))
        }
    }
}

extension Array where Element == TeamRoom {
    /// These with the room the computer just told of: as it now stands, or gone where its conversation has no team any more.
    public func holding(_ raw: JSON) -> [TeamRoom] {
        guard case .object(let o) = raw else { return self }
        let id = o["id"]?.string ?? ""
        if case .bool(true) = o["removed"] ?? .null { return filter { $0.id != id } }
        guard let room = TeamRoom.from(raw) else { return self }
        return contains { $0.id == room.id } ? map { $0.id == room.id ? room : $0 } : self + [room]
    }
}

public enum TeamMentions {
    /// The members a reader's message addresses with an `@`, in the order it names them: anywhere in it but inside
    /// code, where the `@` does not follow a letter or digit (an address is not a part of another word). The computer
    /// reads a message the same way; this only decides which way the message goes.
    public static func addressed(_ text: String, names: [String]) -> [String] {
        let ordered = names.enumerated().sorted { a, b in
            let left = a.element.unicodeScalars.count, right = b.element.unicodeScalars.count
            return left != right ? left > right : a.offset < b.offset
        }.map(\.element)
        var found: [String] = []
        var fenced = false
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        for line in lines {
            let trimmed = String(line.drop { $0 == " " || $0 == "\t" })
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { fenced.toggle() }
            if fenced { continue }
            var code = false
            var before: Character = " "
            var index = line.startIndex
            while index < line.endIndex {
                let c = line[index]
                if c == "`" {
                    code.toggle()
                } else if c == "@", !code, !(before.isASCII && asciiLetterOrDigit(before)), !"._-/\\".contains(before) {
                    let rest = String(line[line.index(after: index)...])
                    let restUnits = Array(rest.utf16)
                    for name in ordered where !name.isEmpty {
                        let units = Array(name.utf16)
                        guard restUnits.count >= units.count else { continue }
                        let head = String(decoding: restUnits[0..<units.count], as: UTF16.self)
                        guard head.compare(name, options: [.caseInsensitive]) == .orderedSame else { continue }
                        let next: UInt16? = restUnits.count > units.count ? restUnits[units.count] : nil
                        if asciiLetterOrDigit(units[units.count - 1]), let next, asciiLetterOrDigit(next) || next == 95 || next == 45 { continue }
                        if !found.contains(name) { found.append(name) }
                        break
                    }
                }
                before = c
                index = line.index(after: index)
            }
        }
        return found
    }

    /// `text` with every member's address taken out, for where the words are shown beside who they were for.
    public static func without(_ text: String, names: [String]) -> String {
        var said = text
        let ordered = names.enumerated().sorted { a, b in
            let left = a.element.utf16.count, right = b.element.utf16.count
            return left != right ? left > right : a.offset < b.offset
        }.map(\.element)
        for name in ordered where !name.isEmpty {
            let pattern = "(?i)(^|(?<![A-Za-z0-9._/\\\\-]))@" + NSRegularExpression.escapedPattern(for: name) + "[ \\t]?"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let source = said as NSString
            said = regex.stringByReplacingMatches(in: said, range: NSRange(location: 0, length: source.length), withTemplate: "")
        }
        return said.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func asciiLetterOrDigit(_ c: Character) -> Bool {
        guard let value = c.asciiValue else { return false }
        return (value >= 48 && value <= 57) || (value >= 65 && value <= 90) || (value >= 97 && value <= 122)
    }

    private static func asciiLetterOrDigit(_ unit: UInt16) -> Bool {
        (unit >= 48 && unit <= 57) || (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122)
    }
}

/// A part a team often has, to begin a member from. What it says of the part is the reader's to change.
public struct TeamPreset: Codable, Hashable, Sendable {
    public var name: String
    public var brief: String
    public init(name: String, brief: String) { self.name = name; self.brief = brief }
}

public let teamPresets: [TeamPreset] = [
    TeamPreset(name: "前端", brief: "负责界面与交互：页面、组件、样式和前端状态。不改后端接口的实现；需要接口变动时说清楚要什么。"),
    TeamPreset(name: "后端", brief: "负责服务端：接口、数据模型、业务逻辑和它们的测试。不改界面代码；接口有变化时说明字段和用法。"),
    TeamPreset(name: "测试", brief: "负责验证：补测试、跑测试、复现问题并说明结论。发现问题时指出位置和原因，不替别人大改实现。"),
    TeamPreset(name: "评审", brief: "负责审阅改动：找出错误、风险和遗漏，按严重程度列出。只读代码和运行检查，不直接修改。"),
]

/// What a member's turn was begun with, read out of what Pocket put ahead of it.
public struct TeamAsk: Codable, Hashable, Sendable {
    public var dispatch: String
    public var by: String
    public var member: String
    public var text: String
    /// All that came of one thing said is one chain; `depth` is how many times it had been passed on when this was asked.
    public var chain: String
    public var depth: Int
    public var intent: String?
    public var of: [String]

    public init(dispatch: String, by: String, member: String, text: String, chain: String = "", depth: Int = 0, intent: String? = nil, of: [String] = []) {
        self.dispatch = dispatch; self.by = by; self.member = member; self.text = text
        self.chain = chain; self.depth = depth; self.intent = intent; self.of = of
    }

    public var byReader: Bool { by == "user" }
    public var review: Bool { intent == "review" }

    public static func of(context: PocketContext?, text: String) -> TeamAsk? {
        guard let context, context.team, !teamBlank(context.member) else { return nil }
        return TeamAsk(dispatch: context.dispatch, by: teamBlank(context.by) ? "user" : context.by, member: context.member, text: text, chain: context.chain,
                       depth: context.depth, intent: teamText(.string(context.intent)), of: context.of.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }
}

/// What a review came to, read from the answer of the member that was asked for it: whether anything must be fixed,
/// and how many findings it lists. An answer that says neither is no review.
public struct TeamVerdict: Codable, Hashable, Sendable {
    public var pass: Bool?
    public var findings: Int
    public init(pass: Bool?, findings: Int) { self.pass = pass; self.findings = findings }

    private static let linePattern = #"(?m)^ {0,3}::review\{\s*verdict\s*=\s*"(pass|changes)"\s*\}[ \t]*$"#
    private static let fencePattern = #"^(`{3,}|~{3,})"#

    /// `text` without what stands inside code fences: a verdict quoted there as an example says nothing of the review.
    private static func outsideCode(_ text: String) -> String {
        var fence: String?
        var kept = ""
        let rows = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        for row in rows {
            let trimmed = String(row.drop { $0 == " " || $0 == "\t" })
            let marker = firstMatch(fencePattern, in: trimmed)
            if let marker {
                if let opened = fence { fence = marker.hasPrefix(opened) ? nil : opened } else { fence = marker }
            } else if fence == nil {
                kept += row
            }
            kept += "\n"
        }
        return kept
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let source = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: source.length)) else { return nil }
        return source.substring(with: match.range)
    }

    public static func of(_ text: String) -> TeamVerdict? {
        var said: String?
        if let regex = try? NSRegularExpression(pattern: linePattern) {
            let outside = outsideCode(text)
            let source = outside as NSString
            let matches = regex.matches(in: outside, range: NSRange(location: 0, length: source.length))
            if let last = matches.last, last.numberOfRanges > 1 { said = source.substring(with: last.range(at: 1)) }
        }
        let findings = CodeComments.split(text)?.reduce(0) { total, part in
            if case .group(let comments) = part { return total + comments.count }
            return total
        } ?? 0
        if said == nil && findings == 0 { return nil }
        return TeamVerdict(pass: said.map { $0 == "pass" }, findings: findings)
    }
}

/// What the reader says to members, on its way: shown at once, until the members' own conversations tell of it.
/// `failed` once the computer has answered and none of the members it was for could be started: no conversation will
/// ever tell of it, so it stays, saying so, until it is said again or taken away.
public struct TeamOutgoing: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var lead: ThreadKey
    public var text: String
    public var at: Int64
    public var members: [String]
    public var dispatch: String?
    public var failed: Bool
    /// How many turns of each member had ended when the computer answered: one more says a turn ran since.
    public var turns: [String: Int]
    /// The members the page chose rather than the words, and what the page asked of them: said again as they were on a retry.
    public var to: [String]
    public var intent: String?
    public var of: [String]

    public init(id: String, lead: ThreadKey, text: String, at: Int64, members: [String], dispatch: String? = nil, failed: Bool = false,
                turns: [String: Int] = [:], to: [String] = [], intent: String? = nil, of: [String] = []) {
        self.id = id; self.lead = lead; self.text = text; self.at = at; self.members = members; self.dispatch = dispatch; self.failed = failed
        self.turns = turns; self.to = to; self.intent = intent; self.of = of
    }
}
