import XCTest
@testable import PocketCore
@testable import CodexPocket

final class AssistantRecoveryTests: XCTestCase {
    @MainActor func testTaskReceiptBetweenDraftReadAndPublicationDoesNotRestoreSentText() async throws {
        let (model, store) = try fixture()
        let scope = "task-scope"
        try await store.saveDraft("continue this task", scope: scope, revision: 7)
        let saved = try await store.readDraft(scope: scope)
        let journalBeforeReceipt = try await store.outbox(computer: "computer")
        let accepted = OutboxEntry(computer: "computer", scope: scope, action: WireAction("assistant/send"), draft: saved.text, draftRevision: 7)
        try await model.acknowledgeDraft(accepted)
        let published = model.admittedTaskDraft(saved, scope: scope, entries: journalBeforeReceipt)
        XCTAssertEqual(published, DraftSnapshot(revision: 8))
        let persisted = try await store.readDraft(scope: scope)
        XCTAssertEqual(persisted, published)
    }

    @MainActor func testRestartAfterTaskEnqueueBeforeDraftCleanupDoesNotOfferDuplicateSend() async throws {
        let (model, store) = try fixture()
        let scope = "task-scope"
        try await store.saveDraft("continue", scope: scope, revision: 3)
        let queued = OutboxEntry(computer: "computer", scope: scope, action: WireAction("assistant/send", ["conversationId": "original", "taskId": "task"]), draft: "continue", draftRevision: 3)
        try await store.enqueue(queued)
        // Reproduce a process ending after enqueue but before consumeDraft.
        let saved = try await store.readDraft(scope: scope)
        let journal = try await store.outbox(computer: "computer")
        XCTAssertEqual(model.admittedTaskDraft(saved, scope: scope, entries: journal), DraftSnapshot(revision: 4))
        XCTAssertEqual(journal.first?.state, .waiting)
        XCTAssertEqual(journal.first?.params["conversationId"], "original")
        try await store.saveDraft("new thought", scope: scope, revision: 5)
        let newer = try await store.readDraft(scope: scope)
        XCTAssertEqual(model.admittedTaskDraft(newer, scope: scope, entries: journal), newer)
    }

    @MainActor func testHiddenAssistantCannotAutomaticallyPrepare() async throws {
        let (model, store) = try fixture()
        model.online = true; model.capabilities = ["assistant/prepare"]; model.tab = 0
        model.assistant.read(["scopeId": "scope", "runtimeId": "runtime", "fresh": true, "preparationStatus": "idle", "enabled": false])
        XCTAssertTrue(model.assistant.needsAutomaticPreparation)
        try await model.prepareAssistantIfSafe()
        let entries = try await store.outbox(computer: "computer")
        XCTAssertTrue(entries.isEmpty)
    }

    @MainActor func testFolderReadbackAllowsPreparedRuntimeButRejectsChangedHostOrProfile() async throws {
        let (model, _) = try fixture()
        let code: JSON = ["v": 1, "expiresAt": 200, "relayUrl": "wss://relay.example", "room": "room", "phoneToken": "secret", "certificateSha256": .string(String(repeating: "a", count: 64)), "pairingToken": "once"]
        model.computer = try PairedComputer(code: PairingCode(text: code.encoded(), now: 100), reply: ["computerId": "computer", "deviceId": "device", "deviceSecret": "credential"])
        model.assistant.read(["scopeId": "profile", "runtimeId": "old", "conversationId": "conversation"])
        let context = try model.assistantContext()
        model.assistant.raw["runtimeId"] = "prepared-runtime"
        XCTAssertNoThrow(try model.checkAssistantFolderScope(context))
        model.assistant.raw["scopeId"] = "other-profile"
        XCTAssertThrowsError(try model.checkAssistantFolderScope(context))
        model.assistant.raw["scopeId"] = "profile"; model.generation &+= 1
        XCTAssertThrowsError(try model.checkAssistantFolderScope(context))
        model.generation = context.generation; model.computer = nil
        XCTAssertThrowsError(try model.checkAssistantFolderScope(context))
    }

    @MainActor private func fixture() throws -> (PocketModel, PocketStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root), model = PocketModel()
        model.store = store
        addTeardownBlock {
            await MainActor.run { model.store = nil }
            try await store.close()
            try FileManager.default.removeItem(at: root)
        }
        return (model, store)
    }
}
