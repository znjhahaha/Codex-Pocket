import Foundation
import PocketCore

extension PocketModel {
    func publishAttachments(_ snapshot: AttachmentDraft, scope: String) {
        guard selected?.id == scope else { return }
        var restored = snapshot
        restored.consume(acceptedAttachments[scope] ?? [])
        // Imports completed while the cached draft was loading are new choices.
        let existing = Set(restored.items.map(\.id))
        let added = attachmentDraft.items.filter { !existing.contains($0.id) && !restored.consumed.contains($0.id) }
        if !added.isEmpty {
            restored.items += added
            restored.revision = max(restored.revision, attachmentDraft.revision) &+ 1
        }
        attachmentDraft = restored
    }
    func acknowledgeAttachments(_ entry: OutboxEntry) async throws {
        guard let ids = entry.attachmentIDs, !ids.isEmpty, let store else { return }
        // Fence publication before awaiting SQLite, just as for text drafts.
        acceptedAttachments[entry.scope, default: []].formUnion(ids)
        if computer?.id == entry.computer, selected?.id == entry.scope { attachmentDraft.consume(ids) }
        try await store.consumeAttachments(scope: entry.scope, ids: ids)
    }
    func removeAttachment(_ id: String) {
        guard let scope = selected?.id, let store else { return }
        acceptedAttachments[scope, default: []].insert(id)
        attachmentDraft.items.removeAll { $0.id == id }; attachmentDraft.revision &+= 1
        Task {
            do { try await store.consumeAttachments(scope: scope, ids: [id]) }
            catch { storageError = Self.friendly(error) }
        }
    }
    func keepAttachment(_ item: DraftAttachment, scope: String) async throws {
        guard let store else { throw PocketError.storage("not_initialized") }
        // Persist by identity even while the full draft is being restored or
        // after its page has closed. Text restoration must not swallow imports.
        if selected?.id == scope { attachmentDraft.items.append(item); attachmentDraft.revision &+= 1 }
        let saved = try await store.insertAttachment(item, scope: scope)
        if selected?.id == scope {
            attachmentDraft.revision = max(attachmentDraft.revision, saved.revision)
            await saveDrafts()
        }
    }
    struct DraftRestoreTicket: Equatable {
        var scope: String
        var assistant: Bool
        var changes: UInt64
    }
    func beginDraftRestoration(scope: String, assistant: Bool = false) -> DraftRestoreTicket {
        let floor = draftAcceptanceFloor[scope] ?? 0
        if assistant {
            assistantDraft = ""; assistantDraftRevision = floor; assistantDraftChanges &+= 1
            restoringAssistantDraftScope = scope
        } else {
            draft = ""; draftReferences = []; draftRevision = floor; draftChanges &+= 1
        }
        let ticket = DraftRestoreTicket(scope: scope, assistant: assistant, changes: assistant ? assistantDraftChanges : draftChanges)
        if !assistant { restoringDraft = ticket }
        return ticket
    }
    func publishDraft(_ snapshot: DraftSnapshot, ticket: DraftRestoreTicket) {
        guard ticket.assistant ? assistantScope == ticket.scope : selected?.id == ticket.scope else { return }
        let floor = draftAcceptanceFloor[ticket.scope] ?? 0
        let admitted = snapshot.revision < floor ? DraftSnapshot(revision: floor) : snapshot
        if ticket.assistant {
            restoringAssistantDraftScope = nil
            if assistantDraftChanges == ticket.changes { assistantDraft = admitted.text; assistantDraftRevision = admitted.revision }
            else {
                // Typing while loading belongs to the current composer. Rebase it above the stored
                // revision before its first save rather than replacing it with the read result.
                assistantDraftRevision = max(assistantDraftRevision, admitted.revision)
                updateAssistantDraft(assistantDraft)
            }
        } else {
            guard restoringDraft == ticket else { return }
            restoringDraft = nil
            if draftChanges == ticket.changes { draft = admitted.text; draftReferences = admitted.references; draftRevision = admitted.revision }
            else {
                draftRevision = max(draftRevision, admitted.revision)
                keepReferenceDraft(ReferenceDraft(text: draft, spans: draftReferences))
            }
        }
    }
    func admitDraftReceipt(scope: String, nextRevision: UInt64) {
        draftAcceptanceFloor[scope] = max(draftAcceptanceFloor[scope] ?? 0, nextRevision)
    }
    func restoreAssistantDraft() async throws {
        guard let store else { return }
        let scope = assistantScope, ticket = beginDraftRestoration(scope: assistantScope, assistant: true)
        defer { if restoringAssistantDraftScope == scope { restoringAssistantDraftScope = nil } }
        let snapshot = try await store.readDraft(scope: scope)
        guard assistantScope == scope else { throw PocketError.staleConnection }
        publishDraft(snapshot, ticket: ticket)
    }
}
