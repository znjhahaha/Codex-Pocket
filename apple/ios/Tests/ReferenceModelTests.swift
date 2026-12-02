import XCTest
@testable import PocketCore
@testable import CodexPocket

final class ReferenceModelTests: XCTestCase {
    @MainActor func testSelectedReferencePersistsAndRestoresWithDraft() async throws {
        let model = try await fixture()
        let context = try model.referenceContext()
        let reading = try await model.loadReferenceCatalog(context: context)
        let skill = try XCTUnwrap(reading.catalog.entries.first { $0.type == "skill" })
        try model.insertReference(skill, from: reading)
        await model.saveDrafts()
        let scope = try XCTUnwrap(model.selected?.id)
        let saved = try await XCTUnwrap(model.store).readDraft(scope: scope)
        XCTAssertEqual(saved.references.count, 1)
        let ticket = model.beginDraftRestoration(scope: scope)
        model.publishDraft(saved, ticket: ticket)
        XCTAssertEqual(model.draftReferences, saved.references)
        XCTAssertEqual(model.draft, "代码审阅 ")
    }
    @MainActor func testReconnectionDuringCatalogReadRejectsLateChoices() async throws {
        let model = try await fixture(), context = try model.referenceContext()
        model.referenceFixture?.onRead = { _ in model.generation &+= 1 }
        do { _ = try await model.loadReferenceCatalog(context: context); XCTFail("Late catalog") }
        catch { XCTAssertEqual(error as? PocketError, .staleConnection) }
        XCTAssertTrue(model.draftReferences.isEmpty)
    }
    @MainActor func testUnknownReferenceWriteIsNotRepeatedAndRetainsDraft() async throws {
        let model = try await fixture(), context = try model.referenceContext()
        let reading = try await model.loadReferenceCatalog(context: context)
        try model.insertReference(XCTUnwrap(reading.catalog.entries.first { $0.type == "skill" }), from: reading)
        let draft = ReferenceDraft(text: model.draft, spans: model.draftReferences)
        let prepared = try await model.prepareReferences(draft, context: context)
        let action = try Payloads.send(chat: XCTUnwrap(model.selected), text: prepared.text, input: prepared.native,
                                      activeTurn: nil, steer: false, settings: model.settings, clientID: "client")
        await model.saveDrafts()
        model.referenceFixture?.receipt = ["status": "unknown"]
        for _ in 0..<2 {
            do { _ = try await model.mutate(action, scope: context.scope.key.encoded, draft: draft.text, draftRevision: model.draftRevision, referenceContext: context); XCTFail("Uncertain write") }
            catch PocketError.uncertain(_) {} catch { XCTFail("\(error)") }
        }
        XCTAssertEqual(model.referenceFixture?.writes.count, 1)
        XCTAssertEqual(model.draftReferences.count, 1)
        let input = model.referenceFixture?.writes.first?["params"]["input"].array ?? []
        XCTAssertEqual(input.filter { $0["type"] == "skill" }.count, 1)
    }
    @MainActor func testRemovedSkillStopsBeforeSendingAndPlainTextNeedsNoCatalog() async throws {
        let model = try await fixture(), context = try model.referenceContext()
        let reading = try await model.loadReferenceCatalog(context: context)
        try model.insertReference(XCTUnwrap(reading.catalog.entries.first { $0.type == "skill" }), from: reading)
        model.referenceFixture?.catalog = ["data": [], "unsupported": ["skills/list"]]
        do { _ = try await model.prepareReferences(ReferenceDraft(text: model.draft, spans: model.draftReferences), context: context); XCTFail("Removed skill") } catch {}
        XCTAssertTrue(model.referenceFixture?.writes.isEmpty == true)
        model.updateReferenceText("$review", edit: nil)
        XCTAssertTrue(model.draftReferences.isEmpty)
        XCTAssertTrue(ReferenceDraft(text: model.draft).prepared.native.isEmpty)
    }
    @MainActor private func fixture() async throws -> PocketModel {
        let model = PocketModel()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root)
        model.store = store; model.testFixture = true; model.referenceFixture = ReferenceFixture()
        let code: JSON = ["v": 1, "expiresAt": 200, "relayUrl": "wss://fixture.invalid", "room": "room", "phoneToken": "test", "certificateSha256": .string(String(repeating: "a", count: 64)), "pairingToken": "test"]
        model.computer = try PairedComputer(code: PairingCode(text: code.encoded(), now: 100), reply: ["computerId": "computer", "deviceId": "device", "deviceSecret": "test"])
        model.online = true; model.capabilities = ["references/list", "workspace/list"]
        model.runtimes = [Runtime(["id": "runtime", "configStoreId": "store", "source": "desktop", "online": true])]
        model.selected = Chat(key: ThreadKey(computer: "computer", store: "store", thread: "thread"), runtimeID: "runtime", raw: ["cwd": "/Users/pocket/Projects/Pocket"])
        addTeardownBlock {
            await MainActor.run { model.draftTask?.cancel(); model.store = nil }
            try await store.close(); try FileManager.default.removeItem(at: root)
        }
        return model
    }
}
