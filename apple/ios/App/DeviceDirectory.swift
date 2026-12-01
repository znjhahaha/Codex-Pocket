import Foundation
import PocketCore

extension PocketModel {
    func persistRouteDirectory(_ snapshot: JSON, computerID: String) throws {
        guard let current = computer, current.id == computerID else { throw PocketError.staleConnection }
        let updated = try RouteDirectory.updating(current, from: snapshot)
        guard updated.config != current.config else { return }
        var values = computers
        guard let index = values.firstIndex(where: { $0.id == current.id }) else { throw PocketError.staleConnection }
        values[index] = updated
        try KeychainStore.save(values)
        computers = values; computer = updated
    }
    func refreshRouteDirectory() async throws {
        guard let current = computer, capabilities.contains("routes/list") else { return }
        let snapshot = try await read("routes/list", timeout: 5000)
        try persistRouteDirectory(snapshot, computerID: current.id)
        routesReadAt = Date()
    }
    func loadDevices() async throws {
        guard online, capabilities.contains("devices/list") else { devices = []; return }
        let value = try await read("devices/list")
        devices = value["data"].array.compactMap(PairedDevice.init)
    }
    func revokeDevice(_ target: PairedDevice) async throws {
        guard let owner = computer, devices.contains(where: { $0.id == target.id }) else { throw PocketError.staleConnection }
        let result = try await mutate(target.revokeAction, scope: "revoke:\(target.id)")
        try target.verifyRevocation(result)
        if target.id == owner.deviceID, computers.contains(where: { $0.id == owner.id }) { try await forget(owner) }
        else if computer?.id == owner.id { try await loadDevices() }
    }
    func deviceRevoked(_ id: String) async throws {
        guard let owner = computer else { return }
        devices.removeAll { $0.id == id }
        if let store {
            for command in try await store.outbox(computer: owner.id) where command.method == "devices/revoke" && command.params["deviceId"].string == id && command.state.unresolved {
                try await store.settle(command.id, state: .accepted, result: ["deviceId": .string(id), "revoked": true])
            }
        }
        guard computer?.id == owner.id, owner.deviceID == id else { return }
        try await forget(owner)
    }
}
