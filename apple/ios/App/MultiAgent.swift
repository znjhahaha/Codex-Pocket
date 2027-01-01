import Foundation
import PocketCore

/// CodingAgents.kt and Collab.kt on the phone: the other agents a computer hosts, what their conversations take,
/// and conversations handed on to another agent or given a task by another.
extension PocketModel {
    /// Whether this computer hosts other coding agents beside Codex.
    var hostsAgents: Bool { capabilities.contains(CodingAgents.capability) }

    /// An agent as people call it: the computer's name for it, else the known one, else its id.
    func agentName(_ id: String) -> String {
        CodingAgents.displayName(id, given: agents.first { $0.id == id }?.name ?? runtimes.first { $0.agent == id }?.agentName)
    }

    /// Whose conversation this is, where it is not Codex's.
    func agentMark(_ chat: Chat?) -> String? {
        guard let chat, !chat.isCodex else { return nil }
        return agentName(chat.agent)
    }

    /// The one runtime another agent's conversations live in: its own, in the conversation's config store.
    func agentRuntime(_ chat: Chat) -> Runtime? {
        if chat.isCodex { return nil }
        return runtimes.first { $0.online && $0.agent == chat.agent && $0.storeID == chat.key.store }
    }

    /// Whether `method` may be asked for `chat`. Codex is asked as it always was, also for what an older helper never
    /// listed; another agent's runtime answers a part of the protocol and is asked only for what it says it answers.
    func serves(_ method: String, chat: Chat?) -> Bool {
        guard let chat else { return false }
        let runtime = runtimes.first { $0.id == chat.runtimeID }
        if chat.isCodex && runtime?.isCodex != false { return true }
        return runtime != nil && supports(method, runtime: runtime)
    }

    /// Whether what `method` does is shown for `chat` at all. Codex's conversations show all of it, able or not, as
    /// they always did; another agent's show only what its runtime answers, so nothing of Codex's stands there switched off.
    func offers(_ method: String, chat: Chat? = nil) -> Bool {
        guard let chat = chat ?? selected else { return true }
        return chat.isCodex || serves(method, chat: chat)
    }

    /// The modes of `chat`, where it is another agent's and that agent offers any.
    func agentModesFor(_ chat: Chat? = nil) -> AgentModes? {
        guard let chat = chat ?? selected, !chat.isCodex else { return nil }
        return agentModes[chat.key]
    }

    /// Whether another mode may be asked for now: the conversation is where its agent runs, that runtime says it
    /// takes `agentMode`, and neither a change of mode nor an earlier write of this conversation is still unanswered.
    func canSetAgentMode(_ chat: Chat? = nil) -> Bool {
        guard let chat = chat ?? selected, online, !chat.archived, !chat.subagent, !agentModePending.contains(chat.key) else { return false }
        if chat.key == selected?.key && unresolved { return false }
        guard let home = agentRuntime(chat), home.id == chat.runtimeID else { return false }
        return home.supportsAgentMode && supports("thread/settings/update", runtime: home)
    }

    /// What `chat` takes after a slash, as its agent listed it.
    func agentCommandsFor(_ chat: Chat? = nil) -> [AgentCommand] {
        guard let chat = chat ?? selected, !chat.isCodex else { return [] }
        return agentCommands[chat.key] ?? []
    }

    /// Whether conversations can be linked at all: the computer says it can, and tells this phone of other agents.
    var collaborates: Bool { capabilities.contains(Collab.capability) && hostsAgents }

    /// The links of `chat`, newest first: those that lead away from it (what it was handed on to, the tasks it gave)
    /// and the one that led to it. A link whose far end could not be begun is shown where it was asked for.
    func collabFor(_ chat: Chat? = nil) -> [CollabLink] {
        guard let chat = chat ?? selected else { return [] }
        return collab.filter { $0.from.isOf(chat) || $0.to.isOf(chat) }.sorted { $0.createdAt > $1.createdAt }
    }

    /// Whether `chat` can be handed on or give a task now: it is on a computer that links conversations, it is
    /// reached, it is an ordinary conversation, and something has been said in it or is about to be.
    func canCollaborate(_ chat: Chat? = nil) -> Bool {
        guard let chat = chat ?? selected, collaborates, online, !chat.archived, !chat.subagent, !collabPending else { return false }
        // One of Codex's shown from what was saved is read by any Codex runtime of its store; any other is where it runs.
        return runtimes.contains { $0.online && ($0.id == chat.runtimeID || (chat.isCodex && $0.isCodex && chat.runtimeID == "history:\($0.storeID)")) }
    }

    /// The agents a conversation can be handed to or given to: Codex, then every other agent the computer can run.
    func collabAgents() -> [CollabAgent] {
        [CollabAgent(id: CodingAgents.codex, name: CodingAgents.displayName(CodingAgents.codex))]
            + agents.filter { $0.installed && $0.reason != "adapter_missing" }.map { CollabAgent(id: $0.id, name: $0.name) }
    }

    // MARK: Reading what the computer keeps

    /// The other agents this computer can run, asked only of a helper that hosts them. A read that fails keeps what
    /// was known: the list is looked at again with the next change of runtimes and whenever a conversation is begun.
    func refreshAgents() async {
        guard hostsAgents, online else { return }
        let ticket = generation
        do {
            let reply = try await read("agents/list")
            guard ticket == generation, hostsAgents else { return }
            var seen = Set<String>()
            agents = AgentInfo.list(reply["data"]).filter { seen.insert($0.id).inserted }
        } catch is CancellationError { }
        catch PocketError.staleConnection { }
        catch { /* What was known stays; the list is read again later. */ }
    }

    /// The links between conversations as the computer keeps them; none with a helper that links none.
    func refreshCollab() async {
        guard collaborates, online else { return }
        let ticket = generation
        do {
            let reply = try await read("collab/list")
            guard ticket == generation else { return }
            collab = CollabLink.list(reply["data"])
        } catch is CancellationError { }
        catch PocketError.staleConnection { }
        catch { /* What was known stays. */ }
    }

    /// The modes and slash commands another agent's conversation offers, as its thread says (`thread/read`).
    func loadAgentMeta(_ chat: Chat) async {
        guard !chat.isCodex, online else { return }
        let ticket = selection, link = generation
        guard let reply = try? await native("thread/read", ["threadId": .string(chat.key.thread), "includeTurns": false], runtime: chat.runtimeID) else { return }
        let thread = reply["thread"]
        guard ticket == selection, link == generation, selected?.id == chat.id, thread["id"].string == chat.key.thread else { return }
        agentModes = agentModes.holding(chat, AgentModes(raw: thread["agentModes"]))
        agentCommands = agentCommands.holding(chat, AgentCommand.list(thread["agentCommands"]))
    }

    /// What `thread/start` or `thread/resume` answered about the modes and commands of another agent's conversation.
    func applyAgentMeta(_ chat: Chat, _ answer: JSON) {
        guard !chat.isCodex else { return }
        let thread = answer["thread"]
        agentModes = agentModes.holding(chat, AgentModes(raw: thread["agentModes"]))
        agentCommands = agentCommands.holding(chat, AgentCommand.list(thread["agentCommands"]))
    }

    // MARK: Doing

    /// Hands the open conversation to `agent` (`handoff`), or gives `agent` a task from it (`delegate`), with `note`:
    /// what to go on with, or the task. The computer begins the other conversation; the link says how that went.
    func collaborate(kind: String, agent: String, note: String) async throws {
        guard let chat = selected else { return }
        guard canCollaborate(chat) else { throw PocketError.unavailable("这段对话现在不能交给其他 Agent。") }
        collabPending = true
        defer { collabPending = false }
        let answer = try await read("collab/start", ["runtimeId": .string(chat.runtimeID), "threadId": .string(chat.key.thread), "agent": .string(agent),
                                                     "kind": .string(kind), "note": .string(note.trimmingCharacters(in: .whitespacesAndNewlines))], timeout: 90_000)
        if let link = CollabLink(raw: answer["link"]) { collab = collab.holding(link) }
        // The conversation just begun is one more in the list, and its agent may have been started for it.
        try? await loadChats()
        await refreshAgents()
    }

    /// Opens the conversation at `end` of a link: one already listed, or one the list has yet to tell of.
    func openCollab(_ end: CollabEnd) async {
        guard let computer = computer?.id, end.begun else { return }
        let key = end.key(computer)
        var chat = chats.first { $0.key == key }
        if chat == nil { try? await loadChats(); chat = chats.first { $0.key == key } }
        if chat == nil {
            // Known from the link alone until the list tells of it: it lives where its agent runs.
            let runtime = runtimes.first { $0.online && $0.agent == end.agent && $0.storeID == end.store }
            let raw: JSON = ["id": .string(end.thread), "configStoreId": .string(end.store), "runtimeId": .string(runtime?.id ?? "history:\(end.store)"),
                             "source": .string(runtime?.source ?? "cli"), "name": .string(end.title.isEmpty ? "新对话" : end.title), "agent": .string(end.agent)]
            chat = Chat(key: key, runtimeID: runtime?.id ?? "history:\(end.store)", raw: raw)
        }
        if let chat { try? await open(chat) }
    }

    /// What a task came to leads the next message here, for the reader to say what to do with it.
    func takeBackCollab(_ link: CollabLink, result: String) {
        let lead = "\(link.to.name)：\n\(result)"
        let existing = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        updateDraft((existing.isEmpty ? lead : existing + "\n\n" + lead) + "\n\n")
    }

    /// Stops `agent`'s background program on the computer while nothing runs in it. Its conversations stay, and it is
    /// started again when one is opened. Returns what to tell the reader.
    func stopAgent(_ agent: String) async -> String {
        let name = agentName(agent)
        var notice: String
        do {
            _ = try await read("agents/stop", ["agent": .string(agent)])
            notice = AgentStopNotice.stopped(name: name)
        } catch let refused as any WireRejection where refused.code == "agent_busy" {
            notice = AgentStopNotice.busy(name: name)
        } catch {
            notice = AgentStopNotice.failed(name: name)
        }
        await refreshAgents()
        return notice
    }

    /// Another of the modes the conversation's agent offers. Nothing is shown ahead of the agent: its own notice of
    /// the change says what the mode now is, and the thread is read where that notice did not come.
    func setAgentMode(_ modeId: String) async throws {
        guard let chat = selected, let offered = agentModesFor(chat) else { return }
        guard offered.current != modeId, offered.available.contains(where: { $0.id == modeId }), canSetAgentMode(chat), !chat.conflict,
              !agentModePending.contains(chat.key) else { return }
        agentModePending.insert(chat.key)
        defer { agentModePending.remove(chat.key) }
        let ticket = selection, link = generation
        _ = try await mutate(Payloads.native(runtime: chat.runtimeID, method: "thread/settings/update",
                                             params: ["threadId": .string(chat.key.thread), "agentMode": .string(modeId)]), scope: chat.id)
        if generation == link, agentModesFor(chat)?.current != modeId {
            let answer = try? await native("thread/read", ["threadId": .string(chat.key.thread), "includeTurns": false], runtime: chat.runtimeID)
            if ticket == selection, generation == link, let thread = answer?["thread"], thread["id"].string == chat.key.thread {
                agentModes = agentModes.holding(chat, AgentModes(raw: thread["agentModes"]))
            }
        }
    }
}
