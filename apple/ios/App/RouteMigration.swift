import Foundation
import PocketCore

extension PocketModel {
    func considerDirectRoute() {
        guard directTask == nil, !migratingRoute, Date() >= nextDirectAttempt,
              DirectRoutePolicy.eligible(enabled: UserDefaults.standard.object(forKey: "p2p-enabled") as? Bool ?? true,
                  online: online, route: activeRoute, policy: computer?.config["policy"].string ?? "automatic", capabilities: capabilities) else { return }
        nextDirectAttempt = Date().addingTimeInterval(60)
        directTask = Task { [weak self] in
            guard let self else { return }; defer { directTask = nil }
            do { try await migrateP2P(useStun: UserDefaults.standard.object(forKey: "p2p-stun") as? Bool ?? true, automatic: true) }
            catch { /* The authenticated public route remains in use. */ }
        }
    }
    func migrateP2P(useStun: Bool, automatic: Bool = false) async throws {
        guard !migratingRoute else { return }
        guard online, let old = connection, let paired = computer, paired.config["ssh"].isNull else { throw PocketError.unavailable("请先通过电脑配对连接。") }
        guard capabilities.contains("p2p.v1"), paired.config["policy"].string != "lan" else { throw PocketError.unavailable("当前连接不支持点对点切换。") }
        migratingRoute = true; defer { migratingRoute = false }
        let ticket = generation, candidate = WireConnection()
        do {
            guard await old.availableP2P() else { throw PocketError.unavailable("此构建暂未包含点对点连接组件。") }
            let hello = try await candidate.connectP2P(config: paired.config, signaling: old, credentials: paired.hello, generation: ticket, useStun: useStun)
            try paired.verifyHello(hello)
            guard generation == ticket, connection === old, foreground else { throw PocketError.staleConnection }
            // Admission includes authenticated identity and a successful sync before dropping the signaling route.
            let baseline = try await candidate.request(method: "sync", params: ["cursors": .object(cursors.mapValues(\.json))], commandID: nil)
            guard baseline["snapshotRequired"].array.isEmpty else { throw PocketError.unavailable("对话正在更新，请稍后再切换连接。") }
            guard generation == ticket, connection === old, foreground else { throw PocketError.staleConnection }
            try persistRouteDirectory(hello, computerID: paired.id)
            for event in baseline["events"].array {
                try await consumeEvent(event)
                guard generation == ticket, connection === old, foreground else { throw PocketError.staleConnection }
            }
            guard !automatic || (UserDefaults.standard.object(forKey: "p2p-enabled") as? Bool ?? true) else { throw PocketError.staleConnection }
            approvals = baseline["pendingRequests"].array.compactMap(PendingApproval.init)
            connection = candidate; activeRoute = "p2p"; routeFallback = nil
            // Existing mutations keep their response channel. New calls now
            // use the verified candidate; this never replays an old request.
            await old.retire()
        } catch {
            if generation == ticket, connection === old, foreground {
                routeFallback = WireConnection.directFallback(for: error)
            }
            await candidate.disconnect(); throw error
        }
    }
}
