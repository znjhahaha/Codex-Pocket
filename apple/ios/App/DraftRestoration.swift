import Foundation
import PocketCore

extension PocketModel {
    struct DraftRestoreTicket {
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
            draft = ""; draftRevision = floor; draftChanges &+= 1
            restoringDraftScope = scope
        }
        return DraftRestoreTicket(scope: scope, assistant: assistant, changes: assistant ? assistantDraftChanges : draftChanges)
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
            restoringDraftScope = nil
            if draftChanges == ticket.changes { draft = admitted.text; draftRevision = admitted.revision }
            else { draftRevision = max(draftRevision, admitted.revision); updateDraft(draft) }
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
