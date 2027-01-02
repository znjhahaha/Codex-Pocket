import Foundation
import PocketCore

/// The open conversation's running terminals: what Codex lists where the computer can say, otherwise the conversation's
/// own rows; a command the reader stops is marked on its row so it never reads as a failure.
extension PocketModel {
    func terminalsBeat() async {
        guard let chat = selected, !testFixture else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if !ConversationTerminals.due(terminals, chat.key, dirty: terminalsDirty, now: now) { return }
        await readTerminals(chat)
    }
    func readTerminals(_ chat: Chat) async {
        guard selected?.id == chat.id else { return }
        let ticket = selection, now = Int64(Date().timeIntervalSince1970 * 1000)
        terminalsDirty = false
        let runtime = runtimes.first { $0.id == chat.runtimeID }
        func settle(_ listed: [RunningTerminal], _ supported: Bool?) {
            guard selected?.id == chat.id, selection == ticket else { return }
            let previous = terminals.chat == chat.key ? terminals : nil
            var seen: [String: Int64] = [:]
            for terminal in listed { seen[terminal.processId] = previous?.seenAt[terminal.processId] ?? now }
            let stopping = (previous?.stopping ?? []).intersection(seen.keys)
            terminals = TerminalsState(chat: chat.key, listed: listed, supported: supported, stopping: stopping, readAt: now, seenAt: seen, watched: previous?.watched == true)
        }
        guard let runtime, runtime.online, !chat.conflict, supports(ConversationTerminals.list, runtime: runtime) else {
            settle([], false); return
        }
        var listed: [String: RunningTerminal] = [:]
        var order: [String] = []
        var cursor: JSON = .null
        var seenCursors = Set<JSON>()
        do {
            repeat {
                var params: JSON = ["threadId": .string(chat.key.thread), "limit": 50]
                if !cursor.isNull { params["cursor"] = cursor }
                let reply = try await native(ConversationTerminals.list, params, runtime: chat.runtimeID)
                guard selected?.id == chat.id, selection == ticket else { return }
                for row in reply["data"].array {
                    guard let terminal = ConversationTerminals.parse(row) else { continue }
                    if listed[terminal.processId] == nil { order.append(terminal.processId) }
                    listed[terminal.processId] = terminal
                }
                cursor = reply["nextCursor"]
            } while !cursor.isNull && seenCursors.insert(cursor).inserted && listed.count < 200
            settle(order.compactMap { listed[$0] }, true)
        } catch let failure as DefiniteRejection {
            // A thread that is not loaded has no terminals to list; a computer that cannot say is left to the rows.
            if ["unsupported", "method_not_found", "unsupported_method", "-32601"].contains(failure.code) { settle([], false) }
            else { markRead(chat, ticket, now) }
        } catch {
            markRead(chat, ticket, now)
        }
    }
    private func markRead(_ chat: Chat, _ ticket: UInt64, _ now: Int64) {
        guard selected?.id == chat.id, selection == ticket, terminals.chat == chat.key else { return }
        terminals.readAt = now
    }
    /// The panel of terminals is open or shut: while it is open the list is read every other second.
    func watchTerminals(_ open: Bool) {
        if terminals.watched != open { terminals.watched = open }
        if open { terminalsDirty = true }
    }
    /// Stop one terminal Codex listed for this conversation. Asked for by the reader, and only ever by its native ID.
    func stopTerminal(_ processId: String) {
        guard let chat = selected, terminals.chat == chat.key, let terminal = terminals.listed.first(where: { $0.processId == processId }) else { return }
        let scope = chat.id
        terminals.stopping.insert(processId)
        run("terminal:\(processId)") {
            let receipt: JSON = [ConversationTerminals.stopItem: .string(terminal.itemId)]
            do {
                _ = try await self.mutate(Payloads.native(runtime: chat.runtimeID, method: ConversationTerminals.stop, params: ["processId": .string(processId)]),
                                          scope: scope, draft: (try? receipt.encoded()) ?? "")
            } catch {
                self.terminals.stopping.remove(processId)
                throw error
            }
            await self.confirmTerminalStop(chat.key, terminal.itemId)
            await self.readTerminals(chat)
        }
    }
    /// Applied once the stop is confirmed, whether the write or a later recovery read confirmed it.
    func confirmTerminalStop(_ entry: OutboxEntry) async {
        guard entry.method == "codex/request", entry.params["method"].string == ConversationTerminals.stop,
              let chat = ThreadKey(encoded: entry.scope), let receipt = try? JSON(text: entry.draft) else { return }
        await confirmTerminalStop(chat, receipt[ConversationTerminals.stopItem].string)
    }
    func confirmTerminalStop(_ chat: ThreadKey, _ itemId: String) async {
        guard !itemId.isEmpty else { return }
        let row = StoppedTerminalRow(chat: chat, itemId: itemId)
        if !stoppedTerminals.contains(row) {
            stoppedTerminals.append(row)
            if stoppedTerminals.count > ConversationTerminals.stoppedKept { stoppedTerminals = Array(stoppedTerminals.suffix(ConversationTerminals.stoppedKept)) }
            if let store { try? await store.put(stoppedTerminals.map { $0.preference() }, bucket: "stoppedTerminals", key: chat.computer) }
        }
        terminalsDirty = true
        if selected?.key == chat { timeline = stoppedTimeline(timeline, chat: chat) }
    }
    /// A command the reader ended is not a command that failed, whatever exit code its end left behind.
    func stoppedTimeline(_ timeline: Timeline, chat: ThreadKey) -> Timeline {
        guard !stoppedTerminals.isEmpty else { return timeline }
        let ids = Set(stoppedTerminals.filter { $0.chat == chat || $0.chat == nil }.map(\.itemId))
        return ConversationTerminals.markStopped(timeline, ids)
    }
}
