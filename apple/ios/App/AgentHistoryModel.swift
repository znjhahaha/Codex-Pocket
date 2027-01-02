import Foundation
import PocketCore

/// HistoryImport.kt on the phone: the sessions the computer's other agents keep of their own, begun in their command
/// line or anywhere else, listed and brought into Pocket (`agents/history/list`, `agents/history/import`).
extension PocketModel {
    /// Whether this computer brings in the sessions another agent keeps, begun outside Pocket.
    var historyImport: Bool { hostsAgents && capabilities.contains(AgentHistory.capability) }

    /// One page of `agent`'s own sessions, newest first: where the next begins and the config store its conversations
    /// here are in. Waited on longer than a read of the list: the agent's own files are gone through on the computer.
    func historyList(agent: String, cwd: String? = nil, cursor: String? = nil) async throws -> AgentSessionPage {
        var params: JSON = ["agent": .string(agent)]
        if let cwd, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { params["cwd"] = .string(cwd) }
        if let cursor { params["cursor"] = .string(cursor) }
        let answer = try await read("agents/history/list", params, timeout: 90_000)
        guard let page = AgentSessionPage(agent: agent, raw: answer) else { throw PocketError.protocolFailure("agents/history/list") }
        return page
    }

    /// Brings `session`, which `agent` keeps of a conversation begun outside Pocket, in as one of its conversations
    /// here, with what was said in it; it goes on in that same session. Answers the conversation's id.
    func historyImportSession(agent: String, session: AgentSession) async throws -> String {
        var params: JSON = ["agent": .string(agent), "sessionId": .string(session.sessionId), "cwd": .string(session.cwd)]
        if let title = AgentHistory.title(session.title) { params["title"] = .string(title) }
        if session.updatedAt > 0 { params["updatedAt"] = .integer(session.updatedAt) }
        let answer = try await read("agents/history/import", params, timeout: 120_000)
        return answer["threadId"].string
    }

    /// Why the import page could not do what it asked of the computer, in the reader's words and the agent's own name:
    /// the computer's words for an agent are of whichever conversation is open.
    static func historyFailure(_ error: Error, agent name: String) -> String {
        if let refusal = error as? any WireRejection {
            if ["unsupported", "unsupported_method", "method_not_found", "-32601"].contains(refusal.code) { return "\(name) 没有提供可导入的历史会话" }
            if refusal.code == "agent_busy" { return "\(name) 正在做事，等它这一轮做完再试" }
            if let said = agentUnavailable(name, code: refusal.code) { return said }
            if refusal.code == "agent_start_failed" { return agentNotStarted(name) }
        }
        return friendly(error)
    }

    /// Opens a conversation of `agent` that is already here, by where it lives: one already listed, or one the list has
    /// yet to tell of, in the store its agent's conversations are kept in.
    func openAgentSession(agent: String, store: String, thread: String) async {
        guard let owner = computer?.id, !store.isEmpty, !thread.isEmpty else { return }
        let key = ThreadKey(computer: owner, store: store, thread: thread)
        var chat = chats.first { $0.key == key }
        if chat == nil { try? await loadChats(); chat = chats.first { $0.key == key } }
        if chat == nil {
            let runtime = runtimes.first { $0.online && $0.agent == agent && $0.storeID == store }
            let raw: JSON = ["id": .string(thread), "configStoreId": .string(store), "runtimeId": .string(runtime?.id ?? "history:\(store)"),
                             "source": .string(runtime?.source ?? "cli"), "name": .string("新对话"), "agent": .string(agent)]
            chat = Chat(key: key, runtimeID: runtime?.id ?? "history:\(store)", raw: raw)
        }
        if let chat { try? await open(chat) }
    }

    /// Where a session already stands here, in a word; none for one that is not here yet unless `mixed` lists both kinds.
    static func historySource(_ session: AgentSession, mixed: Bool) -> String? {
        if let member = session.member { return "小组成员 \(member)" }
        if let team = session.team { return "小组「\(team)」的主会话" }
        if session.here { return "已在 Pocket" }
        return mixed ? "未导入" : nil
    }
}
