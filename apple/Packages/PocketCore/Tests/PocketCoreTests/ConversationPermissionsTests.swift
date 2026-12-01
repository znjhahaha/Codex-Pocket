import XCTest
@testable import PocketCore

final class ConversationPermissionsTests: XCTestCase {
    private var chat: Chat { Chat(key: ThreadKey(computer: "computer", store: "store", thread: "thread"), runtimeID: "runtime", raw: [:]) }
    private var context: ConversationPermissionContext { ConversationPermissionContext(chat: chat, generation: 7, selection: 3) }
    private func response(_ current: String = "request", revision: String = "before") -> JSON {
        ["runtimeId": "runtime", "threadId": "thread", "status": "ready", "revision": .string(revision), "currentPresetId": .string(current),
         "presets": [["id": "request", "label": "请求批准", "enabled": true],
                     ["id": "auto", "label": "帮我批准", "enabled": false, "reason": "当前原生协议未提供自动审批"],
                     ["id": "full", "label": "完全访问权限", "description": "不受工作区或网络沙箱限制", "enabled": true],
                     ["id": "custom-opaque", "label": "自定义 · 项目", "enabled": true]]]
    }
    func testAdvertisedOpaquePresetBuildsOnlyTheBrokerUpdateFields() throws {
        let snapshot = try ConversationPermissions(response(), context: context)
        let action = try snapshot.updateAction(presetID: "custom-opaque", confirmedFullAccess: false)
        XCTAssertEqual(action.method, "thread/permissions/update")
        XCTAssertEqual(action.params, ["runtimeId": "runtime", "threadId": "thread", "presetId": "custom-opaque", "expectedRevision": "before"])
        XCTAssertEqual(snapshot.currentPresetID, "request")
        XCTAssertEqual(snapshot.presets.first(where: { $0.id == "auto" })?.reason, "当前原生协议未提供自动审批")
        XCTAssertThrowsError(try snapshot.updateAction(presetID: "auto", confirmedFullAccess: false))
        XCTAssertThrowsError(try snapshot.updateAction(presetID: "invented", confirmedFullAccess: true))
        XCTAssertThrowsError(try snapshot.updateAction(presetID: "full", confirmedFullAccess: false))
        XCTAssertNoThrow(try snapshot.updateAction(presetID: "full", confirmedFullAccess: true))
    }
    func testMissingUnknownSavedPendingAndMalformedStateCannotAuthorizeWrites() throws {
        var invalid: [JSON] = []
        for status in ["saved", "unknown", "unsupported", "initializing", "update_required", "error", "future"] {
            invalid.append(response().merging(["status": .string(status)]))
        }
        for revision in [JSON.null, .integer(12), .string(""), .string("bad\nrevision")] { invalid.append(response().merging(["revision": revision])) }
        invalid += [response().merging(["error": ["apiKey": "do-not-show"]]), response().merging(["pending": ["presetId": "full"]])]
        for raw in invalid {
            let snapshot = try ConversationPermissions(raw, context: context)
            XCTAssertFalse(snapshot.writable)
            XCTAssertThrowsError(try snapshot.updateAction(presetID: "full", confirmedFullAccess: true))
            XCTAssertFalse((snapshot.notice ?? "").contains("do-not-show"))
        }
        let empty = try ConversationPermissions(["runtimeId": "runtime", "threadId": "thread"], context: context)
        XCTAssertTrue(empty.presets.isEmpty); XCTAssertNil(empty.currentPresetID)
    }
    func testAmbiguousIDsAndNonBooleanEnabledNeverBecomeChoices() throws {
        var raw = response()
        raw["presets"] = .array(raw["presets"].array + [["id": "full", "label": 123, "enabled": true], ["id": "string-enabled", "label": "Choice", "enabled": "true"]])
        let snapshot = try ConversationPermissions(raw, context: context)
        XCTAssertFalse(snapshot.presets.contains { $0.id == "full" })
        XCTAssertEqual(snapshot.presets.first { $0.id == "string-enabled" }?.enabled, false)
        XCTAssertThrowsError(try snapshot.updateAction(presetID: "full", confirmedFullAccess: true))
    }
    func testEveryScopeComponentAndReopenedSelectionInvalidateTheSnapshot() throws {
        XCTAssertTrue(context.matches(computer: "computer", chat: chat, generation: 7, selection: 3))
        var variants = [chat, chat, chat, chat]
        variants[0].key.computer = "other"; variants[1].key.store = "other"
        variants[2].key.thread = "other"; variants[3].runtimeID = "other"
        for variant in variants { XCTAssertFalse(context.matches(computer: "computer", chat: variant, generation: 7, selection: 3)) }
        XCTAssertFalse(context.matches(computer: "other", chat: chat, generation: 7, selection: 3))
        XCTAssertFalse(context.matches(computer: "computer", chat: chat, generation: 8, selection: 3))
        XCTAssertFalse(context.matches(computer: "computer", chat: chat, generation: 7, selection: 4))
        for key in ["runtimeId", "threadId", "computerId", "configStoreId"] {
            XCTAssertThrowsError(try ConversationPermissions(response().merging([key: "other"]), context: context))
        }
    }
    func testHistoryWrapperRequiresExactIdentityAndIsAlwaysDisplayOnly() throws {
        var history = chat; history.runtimeID = "history:store"
        let scope = ConversationPermissionContext(chat: history, generation: 7, selection: 3)
        let wrapper = chat.key.selector.merging(["savedPermissions": response().merging(["runtimeId": "history:store"])])
        let saved = try ConversationPermissions.saved(wrapper, context: scope)
        XCTAssertEqual(saved.status, "saved"); XCTAssertNil(saved.revision)
        XCTAssertTrue(saved.presets.allSatisfy { !$0.enabled }); XCTAssertEqual(saved.currentPresetID, "request")
        let unknown = try ConversationPermissions.saved(wrapper.merging(["savedPermissions": response().merging(["runtimeId": "history:store", "status": "unknown", "currentPresetId": .null])]), context: scope)
        XCTAssertEqual(unknown.status, "unknown"); XCTAssertFalse(unknown.writable)
        XCTAssertTrue(unknown.presets.allSatisfy { !$0.enabled }); XCTAssertNil(unknown.currentPresetID)
        XCTAssertNotEqual(unknown.label, "自定义权限")
        for key in ["computerId", "configStoreId", "threadId"] {
            XCTAssertThrowsError(try ConversationPermissions.saved(wrapper.merging([key: "other"]), context: scope))
        }
    }
    @MainActor func testJournalPrecedesWireAndOnlyExactFreshReadbackCompletes() async throws {
        let store = try journal(), snapshot = try ConversationPermissions(response(), context: context)
        // update_permissions returns permissions::response directly, with optional bridge metadata.
        // It has no accepted flag, commandId echo, or nested result envelope.
        let ack = response("full", revision: "adopted").merging(["currentLabel": "完全访问权限", "bridgeVersion": "1.0.0", "permissionProtocol": 1])
        var calls: [String] = [], sentID = ""
        let result = try await ConversationPermissionMutation.perform(snapshot: snapshot, presetID: "full", confirmedFullAccess: true, store: store, validate: {}, write: { action, id in
            calls.append(action.method); sentID = id
            let entry = try await store.entry(id)
            XCTAssertEqual(entry?.state, .submitted); XCTAssertEqual(entry?.scope, self.chat.id)
            XCTAssertEqual(entry?.computer, "computer"); XCTAssertEqual(entry?.params, action.params)
            // PocketWire injects commandId itself; passing it inside params is rejected by the FFI.
            XCTAssertTrue(action.params["commandId"].isNull)
            return ack
        }, read: { action in
            calls.append(action.method)
            XCTAssertEqual(action.params, ["runtimeId": "runtime", "threadId": "thread"])
            return self.response("full", revision: "readback")
        })
        XCTAssertEqual(calls, ["thread/permissions/update", "thread/permissions/read"])
        XCTAssertEqual(result.currentPresetID, "full"); XCTAssertEqual(result.revision, "readback")
        let entry = try await store.entry(sentID); XCTAssertEqual(entry?.state, .accepted)
        XCTAssertEqual(entry?.result, ack)
    }
    @MainActor func testUncertainWriteSurvivesRestartAndBlocksAnotherWriteWithoutReadbackGuessing() async throws {
        let store = try journal(), snapshot = try ConversationPermissions(response(), context: context)
        var writes = 0, reads = 0
        for _ in 0..<2 {
            do {
                _ = try await ConversationPermissionMutation.perform(snapshot: snapshot, presetID: "full", confirmedFullAccess: true, store: store, validate: {}, write: { _, _ in
                    writes += 1; throw PocketError.unavailable("connection ended")
                }, read: { _ in reads += 1; return self.response("full") })
                XCTFail("Uncertainty cannot be resubmitted")
            } catch PocketError.uncertain(_) {} catch { XCTFail("Expected uncertain, got \(error)") }
            try await store.recoverInterrupted(computer: "computer")
        }
        XCTAssertEqual(writes, 1); XCTAssertEqual(reads, 0)
        let entries = try await store.outbox(computer: "computer")
        XCTAssertEqual(entries.count, 1); XCTAssertEqual(entries.first?.state, .unknown)
    }
    @MainActor func testMalformedOrWrongAcknowledgementNeverSettlesAccepted() async throws {
        let acknowledgements: [JSON] = [response("request"), response("full").merging(["threadId": "other"]),
                                         response("full").merging(["status": "unknown"]), ["accepted": true, "result": response("full")]]
        for ack in acknowledgements {
            let store = try journal(), snapshot = try ConversationPermissions(response(), context: context)
            var reads = 0
            do {
                _ = try await ConversationPermissionMutation.perform(snapshot: snapshot, presetID: "full", confirmedFullAccess: true, store: store, validate: {}, write: { _, _ in ack }, read: { _ in reads += 1; return self.response("full") })
                XCTFail("Invalid acknowledgement")
            } catch {}
            let entries = try await store.outbox(computer: "computer")
            XCTAssertEqual(entries.first?.state, .unknown); XCTAssertEqual(reads, 0)
        }
    }
    @MainActor func testAcceptedWriteWithDifferentReadbackDoesNotReportRequestedChoice() async throws {
        let store = try journal(), snapshot = try ConversationPermissions(response(), context: context)
        var writes = 0
        do {
            _ = try await ConversationPermissionMutation.perform(snapshot: snapshot, presetID: "full", confirmedFullAccess: true, store: store, validate: {}, write: { _, _ in writes += 1; return self.response("full") }, read: { _ in self.response("request", revision: "changed-elsewhere") })
            XCTFail("The current state differs")
        } catch { XCTAssertEqual(error as? PocketError, .unavailable("电脑上的权限与这次选择不同，请重新读取。")) }
        XCTAssertEqual(writes, 1)
        let entries = try await store.outbox(computer: "computer"); XCTAssertEqual(entries.first?.state, .accepted)
    }
    @MainActor func testStaleScopeAfterStoreAwaitsNeverReachesTransport() async throws {
        // Fence positions: entry, outbox read, enqueue, claim. Each simulates a switch while suspended.
        for failAt in [2, 3, 4] {
            let store = try journal(), snapshot = try ConversationPermissions(response(), context: context)
            var fences = 0, writes = 0
            do {
                _ = try await ConversationPermissionMutation.perform(snapshot: snapshot, presetID: "full", confirmedFullAccess: true, store: store, validate: {
                    fences += 1; if fences == failAt { throw PocketError.staleConnection }
                }, write: { _, _ in writes += 1; return self.response("full") }, read: { _ in self.response("full") })
                XCTFail("Stale context must stop before transport")
            } catch { XCTAssertEqual(error as? PocketError, .staleConnection) }
            XCTAssertEqual(writes, 0)
            let entries = try await store.outbox(computer: "computer")
            XCTAssertTrue(entries.allSatisfy { $0.state == .cancelled || $0.state == .rejected })
        }
    }
    @MainActor func testScopeChangeWhileWriteIsInFlightRetainsUnknownAndDiscardsLateReply() async throws {
        let store = try journal(), snapshot = try ConversationPermissions(response(), context: context)
        var current = true, reads = 0
        do {
            _ = try await ConversationPermissionMutation.perform(snapshot: snapshot, presetID: "full", confirmedFullAccess: true, store: store, validate: {
                if !current { throw PocketError.staleConnection }
            }, write: { _, _ in current = false; return self.response("full") }, read: { _ in reads += 1; return self.response("full") })
            XCTFail("Late result")
        } catch {}
        XCTAssertEqual(reads, 0)
        let entries = try await store.outbox(computer: "computer"); XCTAssertEqual(entries.first?.state, .unknown)
    }
    @MainActor func testOverlappingSubmissionCannotPassTheDurableClaim() async throws {
        let store = try journal(), snapshot = try ConversationPermissions(response(), context: context)
        let entered = expectation(description: "first write reached transport")
        var resume: CheckedContinuation<JSON, Never>?
        var writes = 0
        let first = Task { @MainActor in
            try await ConversationPermissionMutation.perform(snapshot: snapshot, presetID: "full", confirmedFullAccess: true, store: store, validate: {}, write: { _, _ in
                writes += 1
                return await withCheckedContinuation { continuation in resume = continuation; entered.fulfill() }
            }, read: { _ in self.response("full", revision: "after") })
        }
        await fulfillment(of: [entered], timeout: 3)
        do {
            _ = try await ConversationPermissionMutation.perform(snapshot: snapshot, presetID: "custom-opaque", confirmedFullAccess: false, store: store, validate: {}, write: { _, _ in
                writes += 1; return self.response("custom-opaque")
            }, read: { _ in self.response("custom-opaque") })
            XCTFail("A submitted permission command must block a competing write")
        } catch PocketError.uncertain(_) {} catch { XCTFail("Unexpected error: \(error)") }
        resume?.resume(returning: response("full", revision: "after"))
        _ = try await first.value
        XCTAssertEqual(writes, 1)
        let entries = try await store.outbox(computer: "computer"); XCTAssertEqual(entries.count, 1)
    }
    @MainActor func testRevisionRejectionIsJournaledWithoutReadbackOrReplay() async throws {
        let store = try journal(), snapshot = try ConversationPermissions(response(), context: context)
        var writes = 0, reads = 0
        do {
            _ = try await ConversationPermissionMutation.perform(snapshot: snapshot, presetID: "full", confirmedFullAccess: true, store: store, validate: {}, write: { action, _ in
                writes += 1; XCTAssertEqual(action.params["expectedRevision"], "before")
                throw PermissionRefusal(code: "rejected")
            }, read: { _ in reads += 1; return self.response("full") })
            XCTFail("A stale revision was rejected by the broker")
        } catch let refusal as PermissionRefusal { XCTAssertEqual(refusal.code, "rejected") }
        XCTAssertEqual(writes, 1); XCTAssertEqual(reads, 0)
        let entries = try await store.outbox(computer: "computer"); XCTAssertEqual(entries.first?.state, .rejected)
    }
    @MainActor func testReconnectDuringReadbackCannotPublishIntoNewConnection() async throws {
        let store = try journal(), snapshot = try ConversationPermissions(response(), context: context)
        var connected = true
        do {
            _ = try await ConversationPermissionMutation.perform(snapshot: snapshot, presetID: "full", confirmedFullAccess: true, store: store, validate: {
                if !connected { throw PocketError.staleConnection }
            }, write: { _, _ in self.response("full") }, read: { _ in
                connected = false; return self.response("full", revision: "new-host")
            })
            XCTFail("Readback belongs to the previous connection")
        } catch { XCTAssertEqual(error as? PocketError, .staleConnection) }
        // The already confirmed receipt is retained independently of UI publication.
        let entries = try await store.outbox(computer: "computer"); XCTAssertEqual(entries.first?.state, .accepted)
    }
    private func journal() throws -> PocketStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root); removeAfterClosing(store, root: root); return store
    }
}

private struct PermissionRefusal: WireRejection { let code: String }
