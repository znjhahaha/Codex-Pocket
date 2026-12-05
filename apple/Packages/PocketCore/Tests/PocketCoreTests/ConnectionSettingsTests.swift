import XCTest
@testable import PocketCore

final class ConnectionSettingsTests: XCTestCase {
    func testNewConversationUsesSavedModeOnlyWhenAvailableAndDoesNotDependOnRuntimeOrder() {
        let cli = Runtime(["id": "cli", "source": "cli", "online": true, "capabilities": ["thread/start"]])
        let desktop = Runtime(["id": "desktop", "source": "desktop", "online": true, "capabilities": ["thread/start"]])
        XCTAssertEqual(SessionMode.initial(preferred: .desktop, capabilities: [], runtimes: [cli, desktop]), .desktop)
        XCTAssertEqual(SessionMode.initial(preferred: .cli, capabilities: [], runtimes: [desktop, cli]), .cli)
        XCTAssertEqual(SessionMode.initial(preferred: .desktop, capabilities: [], runtimes: [cli]), .cli)
        XCTAssertEqual(SessionMode.initial(preferred: .desktop, capabilities: ["runtime.desktop.unavailable"], runtimes: []), .cli)
        XCTAssertEqual(SessionMode.initial(preferred: .cli, capabilities: ["runtime/ensure"], runtimes: []), .desktop)
        XCTAssertEqual(SessionMode.initial(preferred: .cli, capabilities: ["runtime/ensure", "runtime.ensure.cli"], runtimes: []), .cli)
        let startingCLI = Runtime(cli.raw.merging(["readiness": ["stage": "native_schema"]]))
        XCTAssertEqual(SessionMode.initial(preferred: .cli, capabilities: [], runtimes: [startingCLI, desktop]), .desktop)
    }
    func testPreferencesRequireKnownModeAndNonnegativeIntegerRevision() throws {
        let value = try SessionPreferences(["defaultMode": "cli", "revision": 3, "future": true])
        XCTAssertEqual(value.mode, .cli)
        let action = value.update(.desktop)
        XCTAssertEqual(action.method, "session/preferences/update")
        XCTAssertEqual(action.params, ["mode": "desktop", "knownRevision": .unsigned(3)])
        for revision in [JSON.null, -1, "3", true, .number(3.5)] {
            XCTAssertThrowsError(try SessionPreferences(["defaultMode": "desktop", "revision": revision]))
        }
        for mode in [JSON.null, "future", true] {
            XCTAssertThrowsError(try SessionPreferences(["defaultMode": mode, "revision": 0]))
        }
        let large = try SessionPreferences(["defaultMode": "desktop", "revision": .unsigned(UInt64.max)])
        XCTAssertEqual(large.update(.cli).params["knownRevision"], .unsigned(UInt64.max))
    }
    func testUpstreamCachePreservesSeparateInstalledRunningAndUnknownEvidence() throws {
        let raw: JSON = ["installed": ["version": "1.2.0", "generation": "install-12345678"],
                         "helper": ["version": "1.1.0", "generation": "running-12345678"],
                         "future": ["large": .unsigned(UInt64.max)]]
        let value = UpstreamVersionObservation(diagnostics: ["upstreamVersions": raw], observedAt: Date(timeIntervalSince1970: 123))
        let decoded = try JSONDecoder().decode(UpstreamVersionObservation.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(decoded, value); XCTAssertEqual(decoded.versions, raw)
        XCTAssertEqual(value.version("installed"), "1.2.0 · install-12")
        XCTAssertEqual(value.version("helper"), "1.1.0 · running-12")
        XCTAssertEqual(value.version("supervisor"), "未知")
    }
    func testPendingOperationsExcludeWaitingTerminalAndOtherComputers() {
        let entries = [entry("old", state: .unknown, time: 1), entry("new", state: .submitted, time: 2),
                       entry("waiting", state: .waiting), entry("accepted", state: .accepted),
                       entry("rejected", state: .rejected), entry("foreign", state: .unknown, computer: "other")]
        XCTAssertEqual(SettingsPendingOperations.entries(entries, computer: "c").map(\.id), ["new", "old"])
        XCTAssertEqual(SettingsPendingOperations.label(entries[0]), "发送消息 · 结果待确认")
        XCTAssertEqual(SettingsPendingOperations.label(entries[0], status: "not_found"), "发送消息 · 未找到记录")
    }
    @MainActor func testStatusQueriesNeverResubmitUnknownOrNotFoundCommands() async throws {
        let transport = SettingsQueryTransport(replies: ["unknown": ["status": "unknown"], "missing": ["status": "not_found"],
                                                       "done": ["status": "accepted"], "refused": ["status": "rejected"]])
        let entries = [entry("unknown", state: .unknown), entry("missing", state: .unknown),
                       entry("done", state: .submitted), entry("refused", state: .submitted), entry("waiting", state: .waiting)]
        var settled: [String: DeliveryState] = [:]
        for _ in 0..<2 {
            let statuses = try await SettingsPendingOperations.inspect(entries, computer: "c", transport: transport, validate: {}, settle: { entry, receipt in
                settled[entry.id] = receipt.terminalState
            })
            XCTAssertEqual(statuses["missing"], "not_found"); XCTAssertEqual(statuses["unknown"], "unknown")
        }
        XCTAssertEqual(settled, ["done": .accepted, "refused": .rejected])
        let calls = await transport.calls
        XCTAssertEqual(calls.count, 8)
        for call in calls {
            XCTAssertEqual(call.method, "commands/status"); XCTAssertNil(call.commandID)
            XCTAssertEqual(Set(call.params.object.keys), ["commandId"])
        }
    }
    @MainActor func testConnectionChangeBeforeReceiptNeverSettlesAnotherComputer() async throws {
        let transport = SettingsQueryTransport(replies: ["done": ["status": "accepted"]])
        var validations = 0, settled = false
        do {
            _ = try await SettingsPendingOperations.inspect([entry("done", state: .unknown)], computer: "c", transport: transport, validate: {
                validations += 1
                if validations == 2 { throw PocketError.staleConnection }
            }, settle: { _, _ in settled = true })
            XCTFail("stale reply must not settle")
        } catch { XCTAssertEqual(error as? PocketError, .staleConnection) }
        XCTAssertFalse(settled)
    }
    private func entry(_ id: String, state: DeliveryState, computer: String = "c", time: TimeInterval = 0) -> OutboxEntry {
        var value = OutboxEntry(computer: computer, scope: "chat", action: WireAction("codex/request", ["method": "turn/start"]), id: id)
        value.state = state; value.created = Date(timeIntervalSince1970: time); return value
    }
}

private actor SettingsQueryTransport: PocketTransport {
    struct Call: Sendable { let method: String; let params: JSON; let commandID: String? }
    let replies: [String: JSON]
    var calls: [Call] = []
    init(replies: [String: JSON]) { self.replies = replies }
    func connect(config: JSON) async throws {}
    func disconnect() async {}
    func nextEvent() async throws -> JSON? { nil }
    func request(method: String, params: JSON, commandID: String?, timeout: UInt32) async throws -> JSON {
        calls.append(Call(method: method, params: params, commandID: commandID))
        return replies[params["commandId"].string] ?? [:]
    }
}
