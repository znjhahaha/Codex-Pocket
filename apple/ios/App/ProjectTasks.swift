import Foundation
import PocketCore

/// ProjectTasks.kt / PocketRepository's follow, continue and summarize: a message the reader chose to follow is kept
/// with the phone's own records, follows the turns sent to continue it, and ends when its last turn completes.
extension PocketModel {
    func followMessage(_ item: TimelineItem, chat: Chat, timeline: Timeline) async throws {
        guard item.kind == "userMessage", !item.turnID.isEmpty, !item.raw["_pocketOptimistic"].bool else { return }
        let task = Follow(thread: chat.key, message: item.id, title: Follow.title(for: item.text, chatTitle: chat.title),
                          project: chat.cwd, turns: [item.turnID], ended: timeline.completedTurns.contains(item.turnID))
        guard follows[task.id] == nil else { return }
        try await saveFollow(task)
    }
    func acceptFollow(_ task: Follow, done: Bool) async throws {
        guard follows[task.id] == task, task.ended else { return }
        var next = task; next.accepted = done
        try await saveFollow(next)
    }
    func linkFollow(_ id: String, thread: ThreadKey, turn: String) async throws {
        guard let task = follows[id] else { return }
        try await saveFollow(task.attach(owner: thread, turn: turn))
    }
    /// A turn that completed closes the task that was following it; the reader then accepts or reopens it.
    func observeFollows(_ key: ThreadKey, timeline: Timeline) async {
        guard !timeline.completedTurns.isEmpty else { return }
        for task in follows.values where task.thread == key && !task.ended && timeline.completedTurns.contains(task.turns.last ?? "") {
            var next = task; next.ended = true
            do { try await saveFollow(next) } catch { storageError = Self.friendly(error) }
        }
    }
    func forgetFollows(computer: String) async {
        follows = [:]
        guard let store else { return }
        do { try await store.put([String: Follow](), bucket: "follows", key: computer) } catch { storageError = Self.friendly(error) }
    }
    private func saveFollow(_ task: Follow) async throws {
        guard follows[task.id] != task else { return }
        follows[task.id] = task
        guard let computer, let store else { return }
        try await store.put(follows, bucket: "follows", key: computer.id)
    }
    /// The computer's own Codex reads the followed turns and writes a short summary. Only offered for a Codex
    /// conversation of the connected computer, while its capability is present.
    /// The summary is written by a Codex of the computer's own: it is not offered for another agent's conversation.
    func canSummarize(_ task: Follow) -> Bool {
        guard online, capabilities.contains("tasks.summary.v1"), task.thread.computer == computer?.id,
              let chat = chats.first(where: { $0.key == task.thread && $0.isCodex }) else { return false }
        return runtimes.contains { $0.id == chat.runtimeID && $0.online }
    }
    func summarize(_ task: Follow) async throws -> String {
        guard online, capabilities.contains("tasks.summary.v1"), task.thread.computer == computer?.id,
              let chat = chats.first(where: { $0.key == task.thread && $0.isCodex }) else { throw PocketError.unavailable("摘要暂时不可用") }
        let timeline: Timeline?
        if selected?.key == task.thread { timeline = self.timeline }
        else { timeline = try await store?.get(Timeline.self, bucket: "timeline", key: task.thread.encoded) }
        guard let excerpts = task.evidence(timeline ?? Timeline()) else { throw PocketError.unavailable("摘要暂时不可用") }
        let ticket = generation
        let reply = try await read("tasks/summary", ["runtimeId": .string(chat.runtimeID), "excerpts": .string(excerpts)], timeout: 180_000)
        guard ticket == generation, follows[task.id] == task else { throw PocketError.staleConnection }
        let summary = reply["summary"].string
        guard !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PocketError.protocolFailure("summary") }
        return summary
    }
    /// Sends the composer's text as the next turn of a followed task, so the new turn is followed too.
    func continueTask(_ task: Follow) async throws {
        guard task.thread == selected?.key, follows[task.id] == task else { return }
        try await send(task: task)
    }
}
