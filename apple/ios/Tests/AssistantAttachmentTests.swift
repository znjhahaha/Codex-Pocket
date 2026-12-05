import XCTest
@testable import PocketCore
@testable import CodexPocket

final class AssistantAttachmentTests: XCTestCase {
    @MainActor func testAcceptedUploadReceiptIsReusedAndWireIsRetained() async throws {
        let (model, store) = try fixture()
        let item = try AssistantAttachments.captured(Data([137,80,78,71,13,10,26,10]), name: "image.png")
        let url = try await AssistantAttachments.file(root: store.root, id: item.id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([137,80,78,71,13,10,26,10]).write(to: url)
        let entry = OutboxEntry(computer: "computer", scope: "scope", action: WireAction("assistant/send", ["message": "look"]), attachmentIDs: [item.id])
        try await model.retainAssistantAttachments([item], entry: entry); try await store.enqueue(entry)
        let upload = OutboxEntry(computer: "computer", scope: "assistant-upload:computer:" + item.id, action: WireAction("attachment/upload"))
        try await store.enqueue(upload)
        let remote = UUID().uuidString
        try await store.settle(upload.id, state: .accepted, result: ["attachmentId": .string(remote)])
        let wire = try await model.prepareAssistantSend(entry)
        XCTAssertEqual(wire["attachments"].array.first?["attachmentId"].string, remote)
        XCTAssertEqual(wire["attachments"].array.first?["type"], "pocketImage")
        try FileManager.default.removeItem(at: url)
        let restored = try await model.prepareAssistantSend(entry)
        XCTAssertEqual(restored, wire)
        let journal = try await store.outbox(computer: "computer")
        XCTAssertEqual(journal.count, 2); XCTAssertEqual(journal.first?.state, .waiting)
    }
    @MainActor func testUnknownUploadDoesNotClaimOrReplayMessage() async throws {
        let (model, store) = try fixture()
        let item = try AssistantAttachments.captured(Data([255,216,255]), name: "image.jpg")
        let url = try await AssistantAttachments.file(root: store.root, id: item.id)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([255,216,255]).write(to: url)
        let entry = OutboxEntry(computer: "computer", scope: "scope", action: WireAction("assistant/send"), attachmentIDs: [item.id])
        try await model.retainAssistantAttachments([item], entry: entry); try await store.enqueue(entry)
        let upload = OutboxEntry(computer: "computer", scope: "assistant-upload:computer:" + item.id, action: WireAction("attachment/upload"))
        try await store.enqueue(upload); try await store.settle(upload.id, state: .unknown)
        do { _ = try await model.prepareAssistantSend(entry); XCTFail("must await upload receipt") }
        catch { XCTAssertEqual(error as? PocketError, .uncertain(upload.id)) }
        let journal = try await store.outbox(computer: "computer")
        XCTAssertEqual(journal.count, 2); XCTAssertEqual(journal.first?.state, .waiting)
    }
    @MainActor private func fixture() throws -> (PocketModel, PocketStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root), model = PocketModel(); model.store = store
        let code: JSON = ["v":1,"expiresAt":200,"relayUrl":"wss://relay.example","room":"room","phoneToken":"fixture","certificateSha256":.string(String(repeating:"a",count:64)),"pairingToken":"once"]
        model.computer = try PairedComputer(code: PairingCode(text: code.encoded(), now: 100), reply: ["computerId":"computer","deviceId":"device","deviceSecret":"fixture"])
        model.assistant.read(["scopeId":"identity","runtimeId":"runtime","conversationId":"conversation"])
        addTeardownBlock { await MainActor.run { model.store = nil }; try await store.close(); try FileManager.default.removeItem(at: root) }
        return (model, store)
    }
}
