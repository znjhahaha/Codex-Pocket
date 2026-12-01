import Foundation
import Security
import PocketCore

enum KeychainStore {
    private static let service = "dev.codexpocket.ios.pairing"
    static func save(_ computers: [PairedComputer]) throws {
        let data = try JSONEncoder().encode(computers)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "computers"]
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            guard SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess else { throw PocketError.storage("keychain_save") }
        } else if status != errSecSuccess { throw PocketError.storage("keychain_update") }
    }
    static func load() throws -> [PairedComputer] {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "computers", kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data else { throw PocketError.storage("keychain_load") }
        return try JSONDecoder().decode([PairedComputer].self, from: data)
    }
}
