import XCTest
@testable import PocketCore
@testable import CodexPocket

final class ConnectionSettingsModelTests: XCTestCase {
    @MainActor func testExistingUnknownWriteBlocksAnotherPreferencesWriteInTheRealJournal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try PocketStore(root: root), model = PocketModel()
        let code: JSON = ["v": 1, "expiresAt": 200, "relayUrl": "wss://fixture.invalid", "room": "room", "phoneToken": "fixture",
                          "certificateSha256": .string(String(repeating: "a", count: 64)), "pairingToken": "fixture"]
        model.computer = try PairedComputer(code: PairingCode(text: code.encoded(), now: 100), reply: ["computerId": "c", "deviceId": "d", "deviceSecret": "fixture"])
        model.store = store; model.online = true
        addTeardownBlock { @MainActor in model.store = nil; try await store.close(); try FileManager.default.removeItem(at: root) }
        let action = try SessionPreferences(["defaultMode": "desktop", "revision": 7]).update(.cli)
        let kept = OutboxEntry(computer: "c", scope: "global", action: action, id: "kept")
        try await store.enqueue(kept); try await store.settle(kept.id, state: .unknown)
        do { _ = try await model.settingsWrite(action); XCTFail("unknown write must not replay") }
        catch { XCTAssertEqual(error as? PocketError, .uncertain("kept")) }
        let entries = try await store.outbox(computer: "c")
        XCTAssertEqual(entries.count, 1); XCTAssertEqual(entries.first?.id, "kept"); XCTAssertEqual(entries.first?.state, .unknown)
    }
    @MainActor func testUpdateUsesFreshRevisionAndAuthoritativeReadback() async {
        let client = SettingsClient(), state = SettingsConnectionState()
        client.replies = [["defaultMode": "desktop", "revision": 7], ["defaultMode": "desktop", "revision": 9]]
        await state.choose(.cli, client: client)
        XCTAssertEqual(client.calls, ["session/preferences/read", "session/preferences/update", "session/preferences/read"])
        XCTAssertEqual(client.writes.first?.params, ["mode": "cli", "knownRevision": .unsigned(7)])
        XCTAssertEqual(state.preferences?.mode, .desktop, "The write's CLI response must not replace authoritative readback")
        XCTAssertEqual(state.preferences?.revision, 9); XCTAssertNil(state.preferencesError)
        XCTAssertTrue(state.canChoose(client.settingsConnectionKey))
    }
    @MainActor func testUnknownUpdateReadsBackOnceAndKeepsUncertainWrite() async {
        let client = SettingsClient(), state = SettingsConnectionState()
        client.replies = [["defaultMode": "desktop", "revision": 7], ["defaultMode": "cli", "revision": 8]]
        client.failure = PocketError.uncertain("kept-command")
        await state.choose(.cli, client: client)
        XCTAssertEqual(client.writes.count, 1)
        XCTAssertEqual(client.calls.last, "session/preferences/read")
        XCTAssertEqual(state.preferences?.mode, .cli); XCTAssertNotNil(state.preferencesError)
    }
    @MainActor func testRevisionConflictRereadsAndShowsExactExplanation() async {
        let client = SettingsClient(), state = SettingsConnectionState()
        client.failure = DefiniteRejection(code: "version_conflict")
        client.replies = [["defaultMode": "desktop", "revision": 7], ["defaultMode": "cli", "revision": 8]]
        await state.choose(.desktop, client: client)
        XCTAssertEqual(state.preferences?.mode, .cli)
        XCTAssertEqual(state.preferencesError, "默认模式已在其他设备更新，请刷新后重试")
    }
    @MainActor func testMalformedReadOrMissingCapabilityCannotAuthorizeMutation() async {
        let client = SettingsClient(), state = SettingsConnectionState()
        client.replies = [["defaultMode": "cli"]]
        await state.choose(.cli, client: client)
        XCTAssertTrue(client.writes.isEmpty); XCTAssertFalse(state.canChoose(client.settingsConnectionKey))
        client.settingsConnectionKey.capabilities.remove("session/preferences/read")
        await state.choose(.cli, client: client)
        XCTAssertTrue(client.writes.isEmpty)
        client.settingsConnectionKey.capabilities = []
        await state.choose(.desktop, client: client)
        XCTAssertEqual(client.calls, ["session/preferences/read"])
    }
    @MainActor func testReconnectDuringReadRejectsOldRevisionBeforeWrite() async {
        let client = SettingsClient(), state = SettingsConnectionState()
        client.afterRead = { client.settingsConnectionKey.generation += 1 }
        await state.choose(.cli, client: client)
        XCTAssertNil(state.preferences); XCTAssertTrue(client.writes.isEmpty)
        XCTAssertFalse(state.canChoose(client.settingsConnectionKey))
    }
    @MainActor func testComputerSwitchDuringWriteDoesNotReadOrDisplayAnotherComputersPreference() async {
        let client = SettingsClient(), state = SettingsConnectionState()
        client.afterWrite = { client.settingsConnectionKey.computer = "other" }
        await state.choose(.cli, client: client)
        XCTAssertEqual(client.calls, ["session/preferences/read", "session/preferences/update"])
        XCTAssertFalse(state.canChoose(client.settingsConnectionKey))
        client.settingsConnectionKey.online = false
        await state.synchronize(client)
        XCTAssertNil(state.preferences); XCTAssertNil(state.observation)
    }
    @MainActor func testDiagnosticsRetainedOfflineButClearedForDifferentComputer() async {
        let client = SettingsClient(), state = SettingsConnectionState()
        _ = try? await state.inspect(client)
        XCTAssertEqual(state.observation?.version("helper"), "1.0.0 · abc")
        client.settingsConnectionKey.online = false
        await state.synchronize(client)
        XCTAssertNotNil(state.observation)
        client.settingsConnectionKey.computer = "other"
        await state.synchronize(client)
        XCTAssertNil(state.observation)
    }
}

@MainActor private final class SettingsClient: SettingsConnectionClient {
    var settingsConnectionKey = SettingsConnectionKey(computer: "c", generation: 1, transport: nil, online: true,
        capabilities: ["session/preferences/read", "session/preferences/update"])
    var settingsConnectionStore: PocketStore? { nil }
    var replies: [JSON] = [["defaultMode": "desktop", "revision": 7]]
    var calls: [String] = []
    var writes: [WireAction] = []
    var failure: Error?
    var afterRead: (() -> Void)?
    var afterWrite: (() -> Void)?
    func settingsRead(_ method: String, timeout: UInt32) async throws -> JSON {
        calls.append(method)
        if method == "diagnostics" {
            XCTAssertEqual(timeout, 5_000)
            return ["upstreamVersions": ["helper": ["version": "1.0.0", "generation": "abc"]]]
        }
        afterRead?()
        return replies.isEmpty ? [:] : replies.removeFirst()
    }
    func settingsWrite(_ action: WireAction) async throws -> JSON {
        calls.append(action.method); writes.append(action); afterWrite?()
        if let failure { throw failure }
        return ["defaultMode": "cli", "revision": 8]
    }
}
