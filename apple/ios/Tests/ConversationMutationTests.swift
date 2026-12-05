import XCTest
@testable import PocketCore
@testable import CodexPocket

@MainActor final class ConversationMutationTests: XCTestCase {
    func testAcceptedSteerRecordsTheRequestedParentForBothReceiptShapes() async throws {
        let replies: [JSON] = [["status": "accepted", "turn": ["id": "child"]], ["status": "accepted", "turnId": "child"]]
        for reply in replies {
            let (model, fixture, _) = try makeModel()
            model.timeline.activeTurn = "parent"; model.updateDraft("adjust this")
            fixture.receipt = reply
            try await model.send(steer: true)
            XCTAssertEqual(model.timeline.turns["child"]?.observedParentID, "parent")
            XCTAssertEqual(fixture.writes.first?["params"]["expectedTurnId"], "parent")
        }
    }

    func testUncertainAndRejectedSteersNeverCreateAParentLink() async throws {
        for status in ["unknown", "rejected"] {
            let (model, fixture, _) = try makeModel()
            model.timeline.activeTurn = "parent"; model.updateDraft("adjust this")
            fixture.receipt = ["status": .string(status), "turnId": "child"]
            do { try await model.send(steer: true); XCTFail("receipt must not confirm the steer") } catch {}
            XCTAssertNil(model.timeline.turns["child"])
            XCTAssertEqual(fixture.writes.count, 1)
        }
    }

    func testAcceptedQueuedSteerKeepsItsLinkIfQueueCleanupIsRejected() async throws {
        let (model, fixture, store) = try makeModel()
        model.timeline.activeTurn = "parent"
        model.queue = [["id": "queued", "input": [["type": "text", "text": "adjust this"]]]]
        fixture.receipt = ["status": "accepted", "turnId": "child"]
        // This fixture accepts steer and explicitly refuses queue/delete.
        do { try await model.steerQueued("queued"); XCTFail("cleanup is unsupported by this fixture") }
        catch let error as DefiniteRejection { XCTAssertEqual(error.code, "unsupported") }
        XCTAssertEqual(model.timeline.turns["child"]?.observedParentID, "parent")
        let journal = try await store.outbox(computer: "c")
        XCTAssertEqual(journal.map(\.state), [.accepted, .rejected])
        XCTAssertEqual(fixture.writes.count, 1)
    }

    func testUncertainUploadLeavesAssistantMessageWaitingBeforeClaim() async throws {
        let (model, fixture, store) = try makeModel()
        model.assistant.read(["scopeId": "identity", "runtimeId": "runtime", "conversationId": "conversation"])
        let data = Data([255, 216, 255]), item = try AssistantAttachments.captured(data, name: "image.jpg")
        let url = try await AssistantAttachments.file(root: store.root, id: item.id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        let message = OutboxEntry(computer: "c", scope: "assistant", action: WireAction("assistant/send"), attachmentIDs: [item.id])
        try await model.retainAssistantAttachments([item], entry: message); try await store.enqueue(message)
        let upload = OutboxEntry(computer: "c", scope: "assistant-upload:c:" + item.id, action: WireAction("attachment/upload"))
        try await store.enqueue(upload); try await store.settle(upload.id, state: .unknown)
        do { _ = try await model.dispatch(message.id); XCTFail("upload must settle before the message is claimed") }
        catch { XCTAssertEqual(error as? PocketError, .uncertain(upload.id)) }
        let saved = try await store.entry(message.id)
        XCTAssertEqual(saved?.state, .waiting)
        XCTAssertTrue(fixture.writes.isEmpty)
        let journal = try await store.outbox(computer: "c")
        XCTAssertEqual(journal.count, 2)
    }

    func testPlainAssistantSendDoesNotPrepareAnAttachmentContext() async throws {
        let (model, _, store) = try makeModel()
        let message = OutboxEntry(computer: "c", scope: "assistant", action: WireAction("assistant/send", ["message": "plain text"]))
        try await store.enqueue(message)
        // Reaching the fixture refusal proves the original dispatch path remains usable.
        do { _ = try await model.dispatch(message.id); XCTFail("assistant/send is unsupported by this fixture") }
        catch let error as DefiniteRejection { XCTAssertEqual(error.code, "unsupported") }
        let prepared = try await store.get(JSON.self, bucket: "assistantWire", key: message.id)
        XCTAssertNil(prepared)
        let saved = try await store.entry(message.id)
        XCTAssertEqual(saved?.state, .rejected)
    }

    func testSubmittedAndUnknownMessagesNeverReprepareOrReplay() async throws {
        for state in [DeliveryState.submitted, .unknown] {
            let (model, fixture, store) = try makeModel()
            let message = OutboxEntry(computer: "c", scope: "assistant", action: WireAction("assistant/send"), attachmentIDs: [UUID().uuidString])
            try await store.enqueue(message); try await store.settle(message.id, state: state)
            do { _ = try await model.dispatch(message.id); XCTFail("must not replay") }
            catch { XCTAssertEqual(error as? PocketError, .uncertain(message.id)) }
            let prepared = try await store.get(JSON.self, bucket: "assistantWire", key: message.id)
            XCTAssertNil(prepared); XCTAssertTrue(fixture.writes.isEmpty)
            let saved = try await store.entry(message.id)
            XCTAssertEqual(saved?.state, state)
        }
    }

    private func makeModel() throws -> (PocketModel, ReferenceFixture, PocketStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = PocketModel(), fixture = ReferenceFixture(), store = try PocketStore(root: root)
        let code: JSON = ["v": 1, "expiresAt": 200, "relayUrl": "wss://fixture.invalid", "room": "room", "phoneToken": "fixture",
                          "certificateSha256": .string(String(repeating: "a", count: 64)), "pairingToken": "fixture"]
        model.computer = try PairedComputer(code: PairingCode(text: code.encoded(), now: 100), reply: ["computerId": "c", "deviceId": "d", "deviceSecret": "fixture"])
        model.store = store; model.testFixture = true; model.referenceFixture = fixture; model.online = true
        model.capabilities = ["turn/start", "turn/steer", "thread/queue/delete"]
        model.runtimes = [Runtime(["id": "r", "configStoreId": "s", "source": "desktop", "online": true])]
        model.selected = Chat(key: ThreadKey(computer: "c", store: "s", thread: "t"), runtimeID: "r", raw: ["cwd": "/project"])
        addTeardownBlock { @MainActor in
            model.draftTask?.cancel(); await model.draftTask?.value
            model.store = nil; try await store.close(); try FileManager.default.removeItem(at: root)
        }
        return (model, fixture, store)
    }
}
