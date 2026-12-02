import XCTest
@testable import PocketCore
@testable import CodexPocket

final class ConversationPermissionsModelTests: XCTestCase {
    @MainActor func testUnadvertisedReadAndWriteCannotUseReadySnapshotAsAuthority() async throws {
        let (model, store) = try fixture()
        let context = try model.conversationPermissionContext(), snapshot = try permissions(context)
        do { _ = try await model.loadConversationPermissions(context: context); XCTFail("No advertised reader") } catch {}
        do { _ = try await model.updateConversationPermission("full", snapshot: snapshot, confirmedFullAccess: true); XCTFail("No advertised writer") } catch {}
        let entries = try await store.outbox(computer: "computer"); XCTAssertTrue(entries.isEmpty)
        XCTAssertFalse(model.busy.contains("conversation-permissions:" + context.key.encoded))
    }
    @MainActor func testNeedsDesktopContextAndForeignOwnerProofRemainReadOnly() throws {
        let (model, _) = try fixture(), context = try model.conversationPermissionContext()
        let proof: JSON = ["threadId": "thread", "runtimeId": "runtime", "ownerRuntimeId": "runtime", "mode": "desktop", "phase": "ready", "canSend": true]
        XCTAssertNil(try model.conversationPermissionControlNotice(proof, context: context))
        let changes: [[String: JSON]] = [["canSend": false], ["phase": "waiting_release"], ["phase": "needs_desktop"]]
        for change in changes {
            XCTAssertNotNil(try model.conversationPermissionControlNotice(proof.merging(change), context: context))
        }
        for key in ["threadId", "runtimeId", "ownerRuntimeId", "mode"] {
            XCTAssertThrowsError(try model.conversationPermissionControlNotice(proof.merging([key: "other"]), context: context))
        }
        // access_snapshot returns the resolved owner's runtimeId, not necessarily the request's runtimeId.
        let transferred = proof.merging(["runtimeId": "replacement", "ownerRuntimeId": "replacement"])
        XCTAssertThrowsError(try model.conversationPermissionControlNotice(transferred, context: context)) {
            XCTAssertEqual($0 as? PocketError, .staleConnection)
        }
        XCTAssertEqual(model.selected?.runtimeID, "runtime")
        let unloaded = proof.merging(["ownerRuntimeId": .null, "canSend": false, "reason": "thread_unloaded"])
        XCTAssertNotNil(try model.conversationPermissionControlNotice(unloaded, context: context))
        model.runtimes = [Runtime(["id": "runtime", "configStoreId": "other", "source": "desktop", "online": true])]
        XCTAssertThrowsError(try model.conversationPermissionControlNotice(proof, context: context))
    }
    @MainActor func testConflictAndSubagentAreDeniedBeforeJournalOrTransport() async throws {
        let (model, store) = try fixture()
        model.capabilities = ["thread/permissions/read", "thread/permissions/update"]
        let context = try model.conversationPermissionContext(), snapshot = try permissions(context)
        for field in ["conflict", "isSubagent"] {
            model.selected?.raw = .object([field: true])
            do { _ = try await model.updateConversationPermission("full", snapshot: snapshot, confirmedFullAccess: true); XCTFail("Unavailable selection") } catch {}
        }
        let entries = try await store.outbox(computer: "computer"); XCTAssertTrue(entries.isEmpty)
    }
    @MainActor func testReopeningSameThreadAndConnectionReplacementInvalidatePermissionForm() throws {
        let (model, _) = try fixture(), context = try model.conversationPermissionContext()
        model.selection &+= 1
        XCTAssertThrowsError(try model.checkConversationPermissionContext(context))
        model.selection = context.selection; model.generation &+= 1
        XCTAssertThrowsError(try model.checkConversationPermissionContext(context))
        model.generation = context.generation; model.selected?.runtimeID = "replacement"
        XCTAssertThrowsError(try model.checkConversationPermissionContext(context))
    }
    private func permissions(_ context: ConversationPermissionContext) throws -> ConversationPermissions {
        try ConversationPermissions(["runtimeId": "runtime", "threadId": "thread", "status": "ready", "revision": "revision", "currentPresetId": "request",
                                     "presets": [["id": "full", "label": "完全访问权限", "enabled": true]]], context: context)
    }
    @MainActor private func fixture() throws -> (PocketModel, PocketStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root), model = PocketModel()
        let code: JSON = ["v": 1, "expiresAt": 200, "relayUrl": "wss://fixture.invalid", "room": "room", "phoneToken": "test", "certificateSha256": .string(String(repeating: "a", count: 64)), "pairingToken": "test"]
        model.computer = try PairedComputer(code: PairingCode(text: code.encoded(), now: 100), reply: ["computerId": "computer", "deviceId": "device", "deviceSecret": "test"])
        model.store = store; model.online = true
        model.selected = Chat(key: ThreadKey(computer: "computer", store: "store", thread: "thread"), runtimeID: "runtime", raw: [:])
        model.runtimes = [Runtime(["id": "runtime", "configStoreId": "store", "source": "desktop", "online": true])]
        addTeardownBlock {
            await MainActor.run { model.store = nil }
            try await store.close(); try FileManager.default.removeItem(at: root)
        }
        return (model, store)
    }
}
