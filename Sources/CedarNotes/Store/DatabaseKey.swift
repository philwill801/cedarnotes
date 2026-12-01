import Foundation
import Security

/// The database encryption key: 32 random bytes, generated once on this Mac and
/// stored in the Keychain as ThisDeviceOnly (never synced, never leaves the
/// device). There is deliberately no plaintext fallback: if the key cannot be
/// loaded or created, the database does not open.
enum DatabaseKey {
    private static let service = "com.cedarbench.cedarnotes.dbkey"
    private static let account = "database"

    /// The raw 32-byte key, or nil when the Keychain refuses.
    static func loadOrCreate() -> [UInt8]? {
        LaunchLog.log("database key: load")
        if let hex = KeychainStore.load(account: account, service: service),
           let key = fromHex(hex), key.count == 32 {
            LaunchLog.log("database key: loaded existing")
            return key
        }
        var key = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, key.count, &key) == errSecSuccess else {
            LaunchLog.log("database key: could not generate")
            return nil
        }
        guard KeychainStore.save(toHex(key), account: account, service: service, thisDeviceOnly: true) else {
            LaunchLog.log("database key: could not store in the Keychain")
            return nil
        }
        LaunchLog.log("database key: created and stored")
        return key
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
