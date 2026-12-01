import Foundation
import Security

/// Generic-password Keychain storage for Google OAuth token sets, one item per
/// Google account. Only this app can read these items.
enum KeychainStore {
    static let defaultService = "com.cedarbench.cedarnotes.google-oauth"

    /// When true the item is ThisDeviceOnly (never leaves the Mac). Used for the
    /// database encryption key.
    @discardableResult
    static func save(_ value: String, account: String, service: String = defaultService, thisDeviceOnly: Bool = false) -> Bool {
        let data = Data(value.utf8)
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        var attrs: [String: Any] = [kSecValueData as String: data]
        if thisDeviceOnly {
            attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess { return true }
        if status != errSecItemNotFound {
            NSLog("CedarNotes: keychain update failed (\(status))")
            return false
        }
        query.merge(attrs) { _, new in new }
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func load(account: String, service: String = defaultService) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func delete(account: String, service: String = defaultService) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Account labels of every stored item for a service.
    static func accounts(service: String = defaultService) -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let list = items as? [[String: Any]] else { return [] }
        return list.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }
}
