import XCTest
import SwiftUI
import UIKit
import PocketCore
@testable import CodexPocket

@MainActor
final class ReferenceSendTests: XCTestCase {
    private func conversation() throws -> (PocketModel, ReferenceFixture) {
        let model = PocketModel(), fixture = ReferenceFixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        model.store = try PocketStore(root: root)
        let code: JSON = ["v": 1, "expiresAt": 200, "relayUrl": "wss://fixture.invalid", "room": "room", "phoneToken": "test", "certificateSha256": .string(String(repeating: "a", count: 64)), "pairingToken": "test"]
        model.computer = try PairedComputer(code: PairingCode(text: code.encoded(), now: 100), reply: ["computerId": "c", "deviceId": "d", "deviceSecret": "test"])
        model.testFixture = true; model.referenceFixture = fixture; model.online = true
        model.capabilities = ["references/list", "turn/start", "thread/queue/add", "turn/steer"]
        model.runtimes = [Runtime(["id": "r", "configStoreId": "s", "source": "desktop", "online": true])]
        model.selected = Chat(key: ThreadKey(computer: "c", store: "s", thread: "t"), runtimeID: "r", raw: ["cwd": "/project"])
        addTeardownBlock { @MainActor in
            fixture.onRead = nil
            model.draftTask?.cancel()
            await model.draftTask?.value
            model.store = nil
            try FileManager.default.removeItem(at: root)
        }
        return (model, fixture)
    }

    @discardableResult private func pickSkill(_ model: PocketModel) async throws -> ReferenceCatalogReading {
        let reading = try await model.loadReferenceCatalog(context: model.referenceContext())
        try model.insertReference(XCTUnwrap(reading.catalog.entries.first { $0.type == "skill" }), from: reading)
        return reading
    }

    func testReplacingSelectedWordsDuringValidationCannotSendTheirOldIdentity() async throws {
        let (model, fixture) = try conversation()
        _ = try await pickSkill(model)
        fixture.onRead = { _ in
            model.updateReferenceText(model.draft, edit: ReferenceTextEdit(start: 0, end: 4, inserted: "代码审阅"))
        }
        do { try await model.send(); XCTFail("Revoked reference was sent") } catch PocketError.unavailable(_) {}
        XCTAssertTrue(fixture.writes.isEmpty)
        XCTAssertTrue(model.draftReferences.isEmpty)
        XCTAssertEqual(model.draft, "代码审阅 ")
    }

    func testLateEditorCallbackCannotOverwritePickerSelection() async throws {
        let (model, _) = try conversation()
        model.updateDraft("hello")
        let binding = Binding(get: { model.draft }, set: model.updateDraft)
        let coordinator = ReferenceEditor(text: binding, onReferenceEdit: model.updateReferenceText).makeCoordinator()
        let view = UITextView()
        coordinator.syncText(view)
        XCTAssertTrue(coordinator.textView(view, shouldChangeTextIn: NSRange(location: 5, length: 0), replacementText: "!"))
        _ = try await pickSkill(model)
        let revision = model.draftRevision
        view.text = "hello!"
        coordinator.textViewDidChange(view)
        XCTAssertEqual(view.text, "hello 代码审阅 ")
        XCTAssertEqual(model.draft, view.text)
        XCTAssertEqual(model.draftReferences.count, 1)
        XCTAssertEqual(model.draftRevision, revision)
    }

    func testRemovedPluginBlocksSendAndNestedFileRevalidatesAtItsOwnPath() async throws {
        let (model, fixture) = try conversation()
        let context = try model.referenceContext()
        let root = try await model.loadReferenceCatalog(context: context)
        try model.insertReference(XCTUnwrap(root.catalog.entries.first { $0.type == "mention" }), from: root)
        fixture.catalog = ["data": [], "unsupported": ["plugin/list"]]
        do { try await model.send(); XCTFail("Unavailable plugin sent") } catch PocketError.unavailable(_) {}
        XCTAssertTrue(fixture.writes.isEmpty)
        model.updateReferenceText("", edit: nil)
        let folder = "/Users/pocket/Projects/Pocket/Sources"
        let files = try await model.loadReferenceCatalog(context: context, path: folder)
        try model.insertReference(XCTUnwrap(files.catalog.entries.first), from: files)
        try await model.send()
        XCTAssertEqual(fixture.reads.last?["path"].string, folder)
        XCTAssertEqual(fixture.reads.last?["query"], "App.swift")
        XCTAssertEqual(fixture.writes.last?["params"]["input"], [["type": "text", "text": .string("@" + folder + "/App.swift")]])
    }

    func testPlainAndAttachmentOnlySendsWorkWithoutCatalog() async throws {
        let (model, fixture) = try conversation()
        model.capabilities.remove("references/list")
        for (turn, steer, method) in [(nil as String?, false, "turn/start"), ("active", false, "thread/queue/add"), ("active", true, "turn/steer")] {
            model.timeline.activeTurn = turn
            model.updateDraft("$review @browser")
            try await model.send(steer: steer)
            XCTAssertEqual(fixture.writes.last?["method"].string, method)
            XCTAssertEqual(fixture.writes.last?["params"]["input"], [["type": "text", "text": "$review @browser"]])
        }
        let photo: JSON = ["type": "pocketImage", "attachmentId": "photo"]
        try await model.keepAttachment(DraftAttachment(input: photo, name: "photo.png"), scope: XCTUnwrap(model.selected?.id))
        try await model.send()
        XCTAssertEqual(fixture.writes.last?["params"]["input"], .array([photo]))
        XCTAssertTrue(fixture.reads.isEmpty)
    }

    func testDraftWriteFailureStopsReferencedMessageBeforeOutbox() async throws {
        let (model, fixture) = try conversation()
        _ = try await pickSkill(model)
        let store = try XCTUnwrap(model.store), scope = try XCTUnwrap(model.selected?.id)
        try await store.put("invalid revision", bucket: "draftRevision", key: scope)
        do { try await model.send(); XCTFail("Undurable draft was sent") } catch is DecodingError {}
        let entries = try await store.outbox(computer: "c")
        XCTAssertTrue(entries.isEmpty)
        XCTAssertTrue(fixture.writes.isEmpty)
        XCTAssertEqual(model.draftReferences.count, 1)
    }

    func testUnknownSendReopensWithSameSelectionAndDoesNotReplay() async throws {
        let (model, fixture) = try conversation()
        let chat = try XCTUnwrap(model.selected)
        _ = try await pickSkill(model)
        let expected = DraftSnapshot(text: model.draft, revision: model.draftRevision, references: model.draftReferences)
        fixture.receipt = ["status": "unknown"]
        do { try await model.send(); XCTFail("Expected uncertain receipt") } catch PocketError.uncertain(_) {}
        await model.closeChat()
        try await model.open(chat)
        XCTAssertEqual(DraftSnapshot(text: model.draft, revision: model.draftRevision, references: model.draftReferences), expected)
        do { try await model.send(); XCTFail("Expected unresolved command") } catch PocketError.uncertain(_) {}
        XCTAssertEqual(fixture.writes.count, 1)
        XCTAssertEqual(fixture.writes.first?["params"]["input"], [
            ["type": "text", "text": "$review"], ["type": "skill", "name": "review", "path": "/skills/review/SKILL.md"]
        ])
    }

    func testSwitchingChatDuringReadCannotWriteOrUseOldCatalog() async throws {
        let (model, fixture) = try conversation()
        let reading = try await pickSkill(model), old = try XCTUnwrap(model.selected)
        let next = Chat(key: ThreadKey(computer: "c", store: "s", thread: "other"), runtimeID: "r", raw: ["cwd": "/different"])
        fixture.onRead = { _ in try await model.open(next) }
        do { try await model.send(); XCTFail("Old window sent") } catch PocketError.staleConnection {}
        XCTAssertTrue(fixture.writes.isEmpty)
        XCTAssertEqual(model.selected?.id, next.id)
        XCTAssertTrue(model.draft.isEmpty)
        try await model.open(old)
        XCTAssertThrowsError(try model.insertReference(XCTUnwrap(reading.catalog.entries.first), from: reading))
        let previous = try model.referenceContext()
        fixture.onRead = { _ in model.connection = WireConnection() }
        do { try await model.send(); XCTFail("Replaced route sent") } catch PocketError.staleConnection {}
        XCTAssertEqual(model.generation, previous.generation)
        XCTAssertThrowsError(try model.checkReferenceContext(previous))
        // Release the unused transport; this fixture never opens a socket.
        model.connection = nil
        let current = try model.referenceContext()
        fixture.onRead = { _ in await model.stopConnection() }
        do { try await model.send(); XCTFail("Old connection sent") } catch PocketError.staleConnection {}
        XCTAssertThrowsError(try model.checkReferenceContext(current))
        XCTAssertTrue(fixture.writes.isEmpty)
    }

    func testClosingWhileRestoringKeepsNewSelectionAboveStoredRevision() async throws {
        let (model, _) = try conversation()
        let chat = try XCTUnwrap(model.selected)
        let store = try XCTUnwrap(model.store)
        try await store.saveDraft("earlier", scope: chat.id, revision: 20)
        let late = model.beginDraftRestoration(scope: chat.id)
        _ = try await pickSkill(model)
        let spans = model.draftReferences
        await model.closeChat()
        try await model.open(chat)
        model.publishDraft(DraftSnapshot(text: "earlier", revision: 20), ticket: late)
        XCTAssertEqual(model.draft, "代码审阅 ")
        XCTAssertEqual(model.draftReferences, spans)
        XCTAssertGreaterThan(model.draftRevision, 20)
        let saved = try await store.readDraft(scope: chat.id)
        XCTAssertEqual(saved, DraftSnapshot(text: model.draft, revision: model.draftRevision, references: spans))
    }

    func testLegacyReceiptCannotClearNewRevisionWithIdenticalWords() async throws {
        let (model, _) = try conversation()
        _ = try await pickSkill(model)
        let scope = try XCTUnwrap(model.selected?.id), store = try XCTUnwrap(model.store)
        await model.saveDrafts()
        let before = try await store.readDraft(scope: scope)
        try await model.acknowledgeDraft(OutboxEntry(computer: "c", scope: scope, action: WireAction("codex/request"), draft: before.text))
        let saved = try await store.readDraft(scope: scope)
        XCTAssertEqual(saved, before)
        XCTAssertEqual(model.draftReferences, before.references)
    }
}
