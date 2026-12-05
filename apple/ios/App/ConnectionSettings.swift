import SwiftUI
import PocketCore

extension Notification.Name {
    static let pocketSessionPreferencesChanged = Notification.Name("pocket.session.preferences.changed")
}

struct SettingsConnectionKey: Hashable {
    var computer: String?
    var generation: UInt64
    var transport: ObjectIdentifier?
    var online: Bool
    var capabilities: Set<String>
}

@MainActor protocol SettingsConnectionClient: AnyObject {
    var settingsConnectionKey: SettingsConnectionKey { get }
    var settingsConnectionStore: PocketStore? { get }
    func settingsRead(_ method: String, timeout: UInt32) async throws -> JSON
    func settingsWrite(_ action: WireAction) async throws -> JSON
}

/// Owned by SettingsView; no second model or outbox. All writes use the existing journal.
@MainActor final class SettingsConnectionState: ObservableObject {
    @Published private(set) var observation: UpstreamVersionObservation?
    @Published private(set) var preferences: SessionPreferences?
    @Published private(set) var preferencesError: String?
    @Published private(set) var readingPreferences = false
    @Published private(set) var updatingPreferences = false
    @Published private(set) var inspecting = false
    @Published private(set) var commandStatuses: [String: String] = [:]
    private var scope: SettingsConnectionKey?
    private var fresh: SettingsConnectionKey?
    private var reads: UInt64 = 0
    private var inspections: UInt64 = 0
    private var updates: UInt64 = 0

    func canChoose(_ key: SettingsConnectionKey) -> Bool {
        key.online && key == fresh && preferences != nil && !readingPreferences && !updatingPreferences &&
            key.capabilities.contains("session/preferences/update")
    }
    private func bind(_ key: SettingsConnectionKey) {
        guard key != scope else { return }
        if scope?.computer != key.computer { observation = nil; preferences = nil; commandStatuses = [:] }
        scope = key; fresh = nil; preferencesError = nil
        reads &+= 1; inspections &+= 1; updates &+= 1
        readingPreferences = false; updatingPreferences = false; inspecting = false
    }
    private func current(_ key: SettingsConnectionKey, _ client: any SettingsConnectionClient) -> Bool {
        scope == key && client.settingsConnectionKey == key && !Task.isCancelled
    }

    /// Call from .task(id: model.settingsConnectionKey); cached evidence remains labelled offline.
    func synchronize(_ client: any SettingsConnectionClient) async {
        let key = client.settingsConnectionKey; bind(key)
        guard let computer = key.computer else { return }
        if observation == nil, let store = client.settingsConnectionStore {
            let saved = try? await store.get(UpstreamVersionObservation.self, bucket: "upstreamVersions", key: computer)
            guard current(key, client) else { return }
            observation = saved
        }
        guard key.online else { return }
        async let versions: Void = inspectQuietly(client)
        async let modes: Void = refreshPreferences(client)
        _ = await (versions, modes)
    }
    private func inspectQuietly(_ client: any SettingsConnectionClient) async {
        // Automatic diagnostics, like connection recovery, do not add a transient error banner.
        try? await inspect(client)
    }
    @discardableResult func inspect(_ client: any SettingsConnectionClient) async throws -> JSON {
        let key = client.settingsConnectionKey; bind(key)
        guard key.online, let computer = key.computer else { throw PocketError.staleConnection }
        inspections &+= 1; let ticket = inspections; inspecting = true
        defer { if ticket == inspections { inspecting = false } }
        let reply = try await client.settingsRead("diagnostics", timeout: 5_000)
        guard current(key, client), ticket == inspections else { throw PocketError.staleConnection }
        let value = UpstreamVersionObservation(diagnostics: reply)
        observation = value
        if let store = client.settingsConnectionStore { try await store.put(value, bucket: "upstreamVersions", key: computer) }
        guard current(key, client), ticket == inspections else { throw PocketError.staleConnection }
        return reply
    }
    func refreshPreferences(_ client: any SettingsConnectionClient) async {
        let key = client.settingsConnectionKey; bind(key)
        guard key.online, key.capabilities.contains("session/preferences/read") else { fresh = nil; return }
        reads &+= 1; let ticket = reads; readingPreferences = true; preferencesError = nil
        defer { if ticket == reads { readingPreferences = false } }
        do {
            let raw = try await client.settingsRead("session/preferences/read", timeout: 15_000)
            let value = try SessionPreferences(raw)
            guard current(key, client), ticket == reads else { return }
            preferences = value; fresh = key
        } catch {
            guard current(key, client), ticket == reads else { return }
            fresh = nil; preferencesError = Self.message(error)
        }
    }
    func choose(_ mode: SessionMode, client: any SettingsConnectionClient) async {
        let key = client.settingsConnectionKey; bind(key)
        guard key.online, !updatingPreferences, key.capabilities.contains("session/preferences/update") else { return }
        updates &+= 1; let ticket = updates; updatingPreferences = true
        defer { if ticket == updates { updatingPreferences = false } }
        if fresh != key { await refreshPreferences(client) }
        guard current(key, client), ticket == updates, fresh == key, let preferences else { return }
        reads &+= 1; readingPreferences = false; fresh = nil; preferencesError = nil
        var failure: Error?
        do { _ = try await client.settingsWrite(preferences.update(mode)) } catch { failure = error }
        guard current(key, client), ticket == updates else { return }
        // The write response is a receipt. Only a new read chooses the displayed default.
        await refreshPreferences(client)
        guard current(key, client), ticket == updates else { return }
        if preferencesError == nil, let failure { preferencesError = Self.message(failure) }
    }
    func inspectCommands(_ model: PocketModel) async throws {
        let key = model.settingsConnectionKey; bind(key)
        let statuses = try await model.inspectSettingsCommands()
        guard current(key, model) else { throw PocketError.staleConnection }
        commandStatuses = statuses
    }
    private static func message(_ error: Error) -> String {
        if let rejection = error as? any WireRejection, rejection.code == "version_conflict" {
            return "默认模式已在其他设备更新，请刷新后重试"
        }
        return PocketModel.friendly(error)
    }
}

extension PocketModel: SettingsConnectionClient {
    var settingsConnectionKey: SettingsConnectionKey {
        SettingsConnectionKey(computer: computer?.id, generation: generation, transport: connection.map(ObjectIdentifier.init), online: online, capabilities: capabilities)
    }
    var settingsConnectionStore: PocketStore? { store }
    func settingsRead(_ method: String, timeout: UInt32) async throws -> JSON { try await read(method, timeout: timeout) }
    func settingsWrite(_ action: WireAction) async throws -> JSON { try await mutate(action, scope: "global") }
    /// PocketModel.receive forwards session/preferences/changed here.
    func publishSessionPreferencesChanged() {
        NotificationCenter.default.post(name: .pocketSessionPreferencesChanged, object: self)
    }

    func initialCreationSessionMode() async throws -> SessionMode {
        let key = settingsConnectionKey
        var preferred = SessionMode.desktop
        if online, capabilities.contains("session/preferences/read") {
            let raw = try await read("session/preferences/read")
            preferred = try SessionPreferences(raw).mode
            guard settingsConnectionKey == key else { throw PocketError.staleConnection }
        }
        return SessionMode.initial(preferred: preferred, capabilities: capabilities, runtimes: runtimes)
    }

    func inspectSettingsCommands() async throws -> [String: String] {
        guard online, let computer, let store, let client = connection else { throw PocketError.staleConnection }
        let key = settingsConnectionKey
        let entries = try await store.outbox(computer: computer.id)
        let statuses = try await SettingsPendingOperations.inspect(entries, computer: computer.id, transport: client, validate: {
            guard self.settingsConnectionKey == key, !Task.isCancelled else { throw PocketError.staleConnection }
        }, settle: { entry, receipt in
            if let state = receipt.terminalState {
                try await store.settle(entry.id, state: state, result: receipt.raw)
                if state == .accepted { try await self.acknowledgeDraft(entry) }
            }
        })
        guard settingsConnectionKey == key else { throw PocketError.staleConnection }
        try await refreshOutbox()
        if edit != nil { try await reconcileEdit() }
        return statuses
    }
    func configureSettingsDirect(enabled: Bool, stun: Bool) {
        UserDefaults.standard.set(enabled, forKey: "p2p-enabled")
        UserDefaults.standard.set(stun, forKey: "p2p-stun")
        if enabled { nextDirectAttempt = .distantPast; considerDirectRoute() }
    }
}
