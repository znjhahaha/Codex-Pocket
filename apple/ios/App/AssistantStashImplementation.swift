import Foundation
import PocketCore

extension PocketModel {
    /// Creates no turn. The user reviews the staged note token and pictures, then sends.
    func stageStashImplementation(_ noteID: Int, worktree: Bool, chat: Chat) async throws {
        guard selected?.id == chat.id, let store, let note = notes.first(where: { $0.id == noteID }) else { throw PocketError.staleConnection }
        updateDraft(StashText.handoff(note, worktree: worktree))
        await saveDrafts()
        for attachment in note.attachments where attachment.image {
            guard selected?.id == chat.id else { throw PocketError.staleConnection }
            let url = try await store.assetURL(attachment.path)
            try await addInputAttachment(url: url)
        }
        guard selected?.id == chat.id else { throw PocketError.staleConnection }
    }
    /// Like Android StashSent, progress changes only after a real send receipt.
    func synchronizeStashLinks() async throws {
        for entry in outbox where entry.state == .accepted && !entry.draft.isEmpty {
            guard let chat = chats.first(where: { $0.id == entry.scope }) else { continue }
            for id in StashText.markers(entry.draft) {
                guard var note = notes.first(where: { $0.id == id }), (note.links?.first { $0.chat == chat.id }?.at ?? .distantPast) < entry.created else { continue }
                if ["collect", "ready"].contains(note.status) { note.status = "doing" }
                if note.project == nil, !chat.cwd.isEmpty { note.project = chat.cwd }
                var links = note.links ?? []; links.removeAll { $0.chat == chat.id }
                links.append(StashConversationLink(chat: chat.id, title: chat.title, project: chat.cwd, last: chat.preview, at: entry.created))
                note.links = links; try await saveNote(note)
            }
        }
    }
    func mergeStashNotes(_ ids: Set<Int>) async throws -> Int? {
        guard let store else { throw PocketError.storage("unavailable") }
        var sources = notes.filter { ids.contains($0.id) }.sorted { $0.id < $1.id }
        guard sources.count >= 2, let target = sources.first?.id else { return sources.first?.id }
        for index in 1..<sources.count {
            for asset in sources[index].attachments {
                let url = try await store.assetURL(asset.path)
                let marker = try await store.addAttachment(noteID: target, name: asset.name, data: Data(contentsOf: url), isImage: asset.image)
                guard let path = StashText.attachments(marker).first?.path else { throw PocketError.storage("stash_merge_asset") }
                sources[index].body = sources[index].body.replacingOccurrences(of: "](\(asset.path))", with: "](\(path))")
            }
        }
        guard let merged = StashMerge.merged(sources) else { return nil }
        // Save the complete note before removing any source; assets are already durable.
        try await saveNote(merged)
        for source in sources.dropFirst() { try await deleteNote(source.id) }
        return merged.id
    }
}
