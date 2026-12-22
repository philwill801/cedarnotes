import Foundation
import Security

/// The database encryption key: 32 random bytes, generated once on this Mac and
/// stored in the Keychain as ThisDeviceOnly (never synced, never leaves the
/// device). There is deliberately no plaintext fallback: if the key cannot be
/// loaded or created, the database does not open.
enum DatabaseKey {
    private static let service = "com.cedarbench.cedarnotes.dbkey"
    private static let account = "database"

    private static let sessionLock = NSLock()
    private static var verifiedSessionKey: [UInt8]?

    static func cacheVerifiedSessionKey(_ key: [UInt8]) {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        verifiedSessionKey = key
    }

    private static func sessionKey() -> [UInt8]? {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return verifiedSessionKey
    }

    /// Stay in the existing macOS file-based Keychain namespace. Do not pass
    /// a data-protection selector or access group on the first upgrade.
    private static func itemQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func lookup(allowAuthenticationUI: Bool = false) -> LibraryKeyResolution.Lookup {
        var query = itemQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        // Quiet startup must not invite interaction. The explicit recovery button may
        // display macOS authentication, but still performs a read of this item only.
        query[kSecUseAuthenticationUI as String] = allowAuthenticationUI ? kSecUseAuthenticationUIAllow : kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        LaunchLog.log("library key: lookup entered (explicit authentication UI allowed: \(allowAuthenticationUI))")
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        LaunchLog.log("library key: lookup returned status \(status)")
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8),
              let key = fromHex(value), key.count == 32 else { return .unavailable }
        return .valid(key)
    }

    private static func addOnly(_ key: [UInt8]) -> LibraryKeyResolution.Insert {
        var item = itemQuery()
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        item[kSecValueData as String] = Data(toHex(key).utf8)
        LaunchLog.log("library key: add entered")
        let status = SecItemAdd(item as CFDictionary, nil)
        LaunchLog.log("library key: add returned status \(status)")
        if status == errSecSuccess { return .added }
        if status == errSecDuplicateItem { return .duplicate }
        return .failed
    }

    /// Recovery only reads the original item. The background rollback verification is quiet;
    /// pass true solely in response to the user asking to try macOS Keychain in the recovery UI.
    static func readOriginalForRecovery(allowAuthenticationUI: Bool = false) -> [UInt8]? {
        LibraryKeyResolution.existing(lookup(allowAuthenticationUI: allowAuthenticationUI))
    }

    /// Return no key if lookup was denied, corrupt, or inconclusive. A new key
    /// is allowed only for a verified fresh or legacy plaintext database.
    static func loadOrCreate() -> [UInt8]? {
        if let key = sessionKey() { return key }
        guard case .absent = LibraryRecovery.configuration(in: Database.storageDirectory()) else { return nil }
        return LibraryKeyResolution.resolve(lookup: { lookup() },
            mayCreate: Database.canCreateLibraryKey,
            generate: {
                var key = [UInt8](repeating: 0, count: 32)
                return SecRandomCopyBytes(kSecRandomDefault, key.count, &key) == errSecSuccess ? key : nil
            }, insert: addOnly)
    }

    static func addRestoreKeyIfAbsent(_ key: [UInt8]) -> Bool {
        guard key.count == 32 else { return false }
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: Data(toHex(key).utf8),
        ]
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func removeRestoreKeyIfEqual(_ key: [UInt8]) -> Bool {
        guard KeychainStore.load(account: account, service: service) == toHex(key) else { return false }
        return KeychainStore.delete(account: account, service: service)
    }

    /// "x'<hex>'" literal form for SQLCipher's sqlcipher_export ATTACH syntax.
    static func hexLiteral(_ key: [UInt8]) -> String {
        "x'\(toHex(key))'"
    }

    static func toHex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func fromHex(_ hex: String) -> [UInt8]? {
        guard hex.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(hex.count / 2)
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            out.append(b)
            i = j
        }
        return out
    }
}
