import Foundation
import PocketCore

/// Team.kt and the team part of PocketRepository.kt on the phone: teams kept in a conversation — a lead, the members
/// it works with, the rules of how far they work by themselves, what each member is at, and what the reader says to
/// them. Each member's own conversation is followed beside the lead's, its turns set among the lead's rows.
extension PocketModel {
    /// Whether conversations can have teams: the computer keeps them, and tells this phone of other agents.
    var teams: Bool { capabilities.contains(Team.capability) && hostsAgents }

    /// Whether the computer keeps a team's rules and takes the rest of what a phone can ask about a member.
    var teamOps: Bool { teams && capabilities.contains(Team.opsCapability) }

    /// Whether the lead sums up all the members' work by itself, is told of whom the reader stopped, and proposes members.
    var teamProposals: Bool { teamOps && capabilities.contains(Team.proposalsCapability) }

    /// The team in `chat`, where it has one.
    func teamFor(_ chat: Chat? = nil) -> TeamRoom? {
        guard let open = chat ?? selected else { return nil }
        return teamRooms.first { $0.leads(open) }
    }

    /// The members' own conversations. They are read in the conversation they are members of, and listed nowhere else.
    func teamMemberKeys() -> Set<ThreadKey> {
        guard let computer = computer?.id else { return [] }
        return Set(teamRooms.flatMap { room in room.members.filter(\.begun).map { $0.key(computer) } })
    }

    /// The team that the conversation `member` is a member's own in, if it is one.
    func teamOf(_ member: ThreadKey) -> TeamRoom? {
        teamRooms.first { room in room.members.contains { $0.begun && $0.key(member.computer) == member } }
    }

    /// What a member's own conversation is called where it is opened alone: the member, and the conversation it is a
    /// member of. Its own title is whatever its agent made of the first thing it was told, which is Pocket's words.
    func memberTitle(_ chat: Chat? = nil) -> String? {
        guard let own = chat ?? selected, let room = teamOf(own.key),
              let member = room.members.first(where: { $0.begun && $0.key(own.key.computer) == own.key }) else { return nil }
        return [member.name, room.title].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The conversations a list shows: all but the members' own.
    func listedChats() -> [Chat] {
        let members = teamMemberKeys()
        return members.isEmpty ? chats : chats.filter { !members.contains($0.key) }
    }

    /// Whether a team can be put in `chat` or changed there now: the computer keeps teams, it is reached, the
    /// conversation is an ordinary one of its own (not a member's, not a subagent's), and where it runs is reached too.
    func canTeam(_ chat: Chat? = nil) -> Bool {
        guard let chat = chat ?? selected, teams, online, !chat.archived, !chat.subagent, !teamPending, !teamMemberKeys().contains(chat.key) else { return false }
        return runtimes.contains { $0.online && ($0.id == chat.runtimeID || (chat.isCodex && $0.isCodex && chat.runtimeID == "history:\($0.storeID)")) }
    }

    /// Whether what the reader said to members is still on its way: some member it was for has it waiting, is at work
    /// on it, or has had a turn end since.
    func teamOnItsWay(_ sent: TeamOutgoing) -> Bool {
        Team.onItsWay(sent, rooms: teamRooms, ops: teamOps)
    }

    // MARK: Reading what the computer keeps

    /// The teams as the computer keeps them, and the ones kept to be used again; none with a helper that keeps none.
    func refreshTeams() async {
        guard teams, online else { return }
        let ticket = generation
        do {
            let answer = try await read("team/list")
            guard ticket == generation, teams else { return }
            teamRooms = TeamRoom.list(answer["rooms"])
            teamTemplates = TeamTemplate.list(answer["templates"])
            followTeam()
        } catch is CancellationError { }
        catch PocketError.staleConnection { }
        catch { /* What was known stays; the list is read again with the next change of runtimes. */ }
    }

    /// Keeps what the members of the open conversation's team say and do. Each one's own conversation is read whole
    /// when it is first followed and again as each of its turns ends; in between, what it does is taken from its events.
    func followTeam() {
        let computer = self.computer?.id
        var wanted: [ThreadKey: TeamMember] = [:]
        if let computer, let room = teamFor() {
            for member in room.members where member.begun { wanted[member.key(computer)] = member }
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let before = memberTimelines
        var next = before.filter { wanted.keys.contains($0.key) }
        for key in wanted.keys where before[key] == nil { next[key] = Timeline() }
        if next.count != before.count || next.keys.contains(where: { before[$0] == nil }) { memberTimelines = next }
        let kept = teamOutgoing.filter { sent in sent.failed || (now - sent.at < 10 * 60_000 && teamOnItsWay(sent)) }
        if kept.count != teamOutgoing.count { teamOutgoing = kept }
        for (key, member) in wanted where before[key] == nil {
            Task { [weak self] in await self?.readMember(key, member) }
        }
    }

    /// Reads a member's own conversation whole, where the runtime it runs in is reached.
    func readMember(_ key: ThreadKey, _ member: TeamMember) async {
        guard let runtime = runtimes.first(where: { $0.online && $0.storeID == member.store && $0.agent == member.agent }) else { return }
        let ticket = generation
        do {
            let reply = try await native("thread/read", ["threadId": .string(member.thread), "includeTurns": true], runtime: runtime.id)
            guard ticket == generation else { return }
            var read = Timeline()
            read.snapshot(reply["thread"]["turns"].array)
            if memberTimelines[key] != nil { memberTimelines[key] = read }
        } catch is CancellationError { }
        catch { /* What its events told stays; the end of its next turn reads it again. */ }
    }

    // MARK: What the reader says to members

    /// What the reader says to members of the open conversation's team: each one addressed is started with it on the computer.
    func teamSend(_ chat: Chat, text: String, members: [String], written: Bool = true, to: [String] = [], intent: String? = nil, of: [String] = []) async throws {
        guard online, connection != nil else { return }
        // Said plainly rather than let go: the words stay where they were written.
        if teamPending { throw PocketError.unavailable("上一条还在发出，稍后再发") }
        if written && !attachmentDraft.items.isEmpty { throw PocketError.unavailable("发给成员的消息暂时不能带附件") }
        // The computer would refuse it: said here, and the words stay where they were written.
        if let full = teamFor(chat)?.members.first(where: { (members + to).contains($0.name) && $0.busy && $0.waiting >= teamQueueLimit }) {
            throw PocketError.unavailable("\(full.name) 排队的事已经满了，等它做完一件再叫")
        }
        let outgoing = TeamOutgoing(id: UUID().uuidString, lead: chat.key, text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                    at: Int64(Date().timeIntervalSince1970 * 1000), members: members, to: to, intent: intent, of: of)
        teamPending = true
        teamOutgoing.append(outgoing)
        if written { updateDraft("") }
        defer { teamPending = false }
        do {
            var params: JSON = ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread), "text": .string(outgoing.text), "commandId": .string(outgoing.id)]
            // Members the page chose rather than the words: their names need not be written.
            if !to.isEmpty { params["to"] = .array(to.map { JSON.string($0) }) }
            if let intent {
                params["intent"] = .string(intent)
                if !of.isEmpty { params["of"] = .array(of.map { JSON.string($0) }) }
            }
            let answer = try await read("team/send", params, timeout: 120_000)
            // A member that was free is started before the computer answers: where none of them could be, nobody has these words.
            let told = TeamRoom.from(answer["room"])?.members.filter { members.contains($0.name) } ?? []
            let begun = told.contains { $0.status != "failed" }
            var turns: [String: Int] = [:]
            for member in told { turns[member.name] = member.turns }
            teamRooms = teamRooms.holding(answer["room"])
            teamOutgoing = teamOutgoing.map { sent in
                guard sent.id == outgoing.id else { return sent }
                var next = sent
                next.dispatch = answer["dispatch"].string
                next.failed = !begun
                next.turns = turns
                return next
            }
            followTeam()
        } catch {
            // Nothing was begun: the words go back to where they were written, unless something else has been written there since.
            teamOutgoing.removeAll { $0.id == outgoing.id }
            if selected?.key == chat.key && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { updateDraft(outgoing.text) }
            throw error
        }
    }

    /// Says `text` to `members` of the open conversation's team without their names being written: what a control on
    /// the page asks of them. `intent` `review` has them review the work of `of` (everyone's where none is named).
    func teamAsk(_ members: [String], _ text: String, intent: String? = nil, of: [String] = []) async throws {
        guard let chat = selected, !members.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, teamOps else { return }
        try await teamSend(chat, text: text, members: members, written: false, to: members, intent: intent, of: of)
    }

    /// What was said to members none of whom could be started, said to them again.
    func teamRetry(_ id: String) async throws {
        guard let sent = teamOutgoing.first(where: { $0.id == id && $0.failed }), let chat = selected, chat.key == sent.lead, online, !teamPending else { return }
        teamOutgoing.removeAll { $0.id == id }
        try await teamSend(chat, text: sent.text, members: sent.members, written: false, to: sent.to, intent: sent.intent, of: sent.of)
    }

    /// What was said to members none of whom could be started, taken away: back to where it was written if nothing else is there.
    func teamForget(_ id: String) {
        guard let sent = teamOutgoing.first(where: { $0.id == id && $0.failed }) else { return }
        teamOutgoing.removeAll { $0.id == id }
        if selected?.key == sent.lead && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { updateDraft(sent.text) }
    }

    /// The member's runtime may not even be running yet. The helper locates it just as for a dispatch. Never replace
    /// the lead's menu, draft or current model while editing a role.
    func teamModels(agent: String, member: String? = nil) async throws -> [NativeModel] {
        guard teams, capabilities.contains(Team.modelsCapability) else { throw PocketError.unavailable("电脑端暂不支持此功能，请更新电脑助手。") }
        guard online, connection != nil else { throw PocketError.unavailable("连接电脑后可继续。") }
        let ticket = generation, scope = selected?.key
        var params: JSON = ["agent": .string(agent)]
        if let member {
            guard let room = teamFor(), room.member(member)?.agent == agent else { throw PocketError.protocolFailure("team_models") }
            params["roomId"] = .string(room.id); params["member"] = .string(member)
        }
        do {
            let answer = try await read(Team.modelsCapability, params, timeout: 45_000)
            guard ticket == generation, selected?.key == scope, answer["agent"].string == agent, case .array(let data) = answer["data"] else {
                throw PocketError.protocolFailure("team_models")
            }
            return data.map(NativeModel.init).filter { !$0.raw["model"].string.isEmpty }
        } catch let refused as any WireRejection {
            if let said = Self.agentUnavailable(agentName(agent), code: refused.code) { throw PocketError.unavailable(said) }
            throw refused
        }
    }

    // MARK: Changing the team

    /// The open conversation's team as it is to be from now on: `members`, all of them. None, and it has no team.
    func teamSave(_ members: [TeamRole], rules: TeamRules? = nil) async throws {
        guard let chat = selected, canTeam(chat), connection != nil else { throw PocketError.unavailable("这段对话现在不能设置小组。") }
        teamPending = true
        defer { teamPending = false }
        var params: JSON = ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread), "members": .array(members.map(\.json))]
        if let rules, teamOps { params["rules"] = rules.json }
        let answer = try await read("team/save", params, timeout: 30_000)
        teamRooms = teamRooms.holding(answer["room"])
        followTeam()
    }

    /// Something asked of the computer about the open conversation's team, answered with the team as it then stands.
    func teamOp(_ method: String, timeout: UInt32 = 30_000, extra: JSON = [:]) async throws {
        guard let room = teamFor(), connection != nil else { throw PocketError.unavailable("这段对话还没有小组。") }
        var params = extra
        params["roomId"] = .string(room.id)
        let answer = try await read(method, params, timeout: timeout)
        teamRooms = teamRooms.holding(answer["room"])
        followTeam()
    }

    /// Stops what `member` of the open conversation's team is doing, or what all of them are.
    func teamStop(member: String? = nil) async throws {
        var extra: JSON = [:]
        if let member { extra["member"] = .string(member) }
        try await teamOp("team/stop", extra: extra)
    }

    /// Stops each of `members`, and nobody else: the ones at work in one round.
    func teamStop(members: [String]) async throws {
        for member in members { try await teamStop(member: member) }
    }

    /// Starts `member` again with what it was last asked.
    func teamAgain(_ member: String) async throws {
        try await teamOp("team/retry", timeout: 120_000, extra: ["member": .string(member)])
    }

    /// Forgets one thing that waits for `member` to be free, or all of it.
    func teamUnqueue(_ member: String, id: String? = nil) async throws {
        var extra: JSON = ["member": .string(member)]
        if let id { extra["id"] = .string(id) }
        try await teamOp("team/unqueue", extra: extra)
    }

    /// Has `member` begin a new conversation the next time it is asked: what it knew is told to it again from the start.
    func teamReset(_ member: String) async throws {
        try await teamOp("team/reset", extra: ["member": .string(member)])
    }

    /// What a member or the lead asked that was not started (`id`, or all of it): started after all, or forgotten.
    func teamHeld(id: String? = nil, start: Bool) async throws {
        var extra: JSON = ["start": .bool(start)]
        if let id { extra["id"] = .string(id) }
        try await teamOp("team/held", timeout: 120_000, extra: extra)
    }

    /// A member the lead proposed (`id`) joins the team (`accept`), as it was proposed or as `role` where the reader
    /// changed it, and is asked what the lead would have it do (`task`, where the reader changed that; empty for
    /// nothing); or it is turned down.
    func teamProposal(_ id: String, accept: Bool, role: TeamRole? = nil, task: String? = nil) async throws {
        var extra: JSON = ["id": .string(id), "accept": .bool(accept)]
        if accept {
            if let role { extra["role"] = role.json }
            if let task { extra["task"] = .string(task.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        try await teamOp("team/proposal", timeout: 120_000, extra: extra)
    }

    /// The open conversation's team with its rules changed and its members as they are.
    func teamRules(_ rules: TeamRules) async throws {
        guard let room = teamFor() else { return }
        try await teamSave(room.members.map(\.role), rules: rules)
    }

    /// Keeps `roles` as a team to be used again, for any project or for the one at `cwd`.
    func teamTemplateSave(name: String, roles: [TeamRole], cwd: String? = nil, id: String? = nil) async throws {
        guard connection != nil else { throw PocketError.unavailable("连接电脑后可继续。") }
        var params: JSON = ["name": .string(name.trimmingCharacters(in: .whitespacesAndNewlines)), "roles": .array(roles.map(\.json))]
        if let id { params["id"] = .string(id) }
        if let cwd, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { params["cwd"] = .string(cwd) }
        let answer = try await read("team/template/save", params)
        teamTemplates = TeamTemplate.list(answer["templates"])
    }

    /// Takes a kept team away.
    func teamTemplateDelete(_ id: String) async throws {
        guard connection != nil else { throw PocketError.unavailable("连接电脑后可继续。") }
        let answer = try await read("team/template/delete", ["id": .string(id)])
        teamTemplates = TeamTemplate.list(answer["templates"])
    }

    /// Opens a member's own conversation, where all it did can be read and it can be spoken to alone.
    func openMember(_ member: TeamMember) async {
        await openCollab(CollabEnd(store: member.store, thread: member.thread, agent: member.agent, name: member.agentName, title: member.name))
    }
}
