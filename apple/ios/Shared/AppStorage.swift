import Foundation
import PocketCore

enum AppStorageLocation {
    // Self-signed previews carry the tester's provisioned group in each signed bundle.
    static let group = Bundle.main.object(forInfoDictionaryKey: "PocketPreviewAppGroup") as? String
        ?? "group.dev.codexpocket.ios"
    static func root() throws -> URL {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw PocketError.storage("app_group_unavailable")
        }
        let root = container.appendingPathComponent("Pocket", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return root
    }
    static func store() throws -> PocketStore { try PocketStore(root: root()) }
}
