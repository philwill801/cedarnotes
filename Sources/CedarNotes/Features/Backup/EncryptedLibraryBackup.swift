import Foundation
import CryptoKit
import CSQLCipher

/// Versioned AES-256-GCM archive with a separate, randomly generated recovery
/// key. Credentials are never collected or copied into the archive.
enum EncryptedLibraryBackup {
    static let suffix = "cedarbackup"
    private static let header = Data("CEDAR-BACKUP-v1\n".utf8)

    static func makeCode() -> String {
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { Data($0).base64EncodedString() }
    }
    private static func key(_ code: String) throws -> SymmetricKey {
        guard let bytes = Data(base64Encoded: code.trimmingCharacters(in: .whitespacesAndNewlines)), bytes.count == 32 else { throw BackupContents.Failure.invalid }
        return SymmetricKey(data: bytes)
    }

    static func encode(_ archive: BackupContents, code: String) throws -> Data {
        try archive.validate()
        let content = try JSONEncoder().encode(archive)
        guard let seal = try AES.GCM.seal(content, using: key(code), authenticating: header).combined else { throw BackupContents.Failure.invalid }
        return header + seal
    }
    static func read(_ data: Data, code: String) throws -> BackupContents {
        guard data.count <= BackupContents.maximumArchiveBytes else { throw BackupContents.Failure.tooLarge }
        guard data.starts(with: header) else { throw BackupContents.Failure.unsupported }
        let contents: BackupContents
        do {
            let ciphertext = try AES.GCM.SealedBox(combined: data.dropFirst(header.count))
            contents = try JSONDecoder().decode(BackupContents.self, from: AES.GCM.open(ciphertext, using: key(code), authenticating: header))
        } catch { throw BackupContents.Failure.invalid }
        try contents.validate()
        return contents
    }

    static func package(database: Data, mediaRoot: URL, libraryKey: [UInt8]) throws -> BackupContents {
        guard database.count <= BackupContents.maximumBytes else { throw BackupContents.Failure.tooLarge }
        let fm = FileManager.default
        var remaining = BackupContents.maximumBytes - database.count
        var media: [BackupContents.Media] = []
        for top in ["audio", "images"] {
            let root = mediaRoot.appendingPathComponent(top, isDirectory: true)
            guard fm.fileExists(atPath: root.path) else { continue }
            let props: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            guard (try root.resourceValues(forKeys: props)).isSymbolicLink != true else { throw BackupContents.Failure.invalid }
            var walkFailed = false
            guard let files = fm.enumerator(at: root, includingPropertiesForKeys: Array(props), options: [.skipsHiddenFiles], errorHandler: { _,_ in walkFailed = true; return false }) else { throw BackupContents.Failure.invalid }
            for case let url as URL in files {
                let p = try url.resourceValues(forKeys: props)
                if p.isSymbolicLink == true { throw BackupContents.Failure.invalid }
                guard p.isRegularFile == true else { continue }
                let rel = top + "/" + url.path.dropFirst(root.path.count + 1)
                // Unknown files are excluded by design; do not silently omit an unsealed recording.
                if rel.hasSuffix(".wav") { throw BackupContents.Failure.invalid }
                guard BackupContents.allowed(rel) else { continue }
                guard let size = p.fileSize, size <= remaining, media.count < 10_000 else { throw BackupContents.Failure.tooLarge }
                let data = try Data(contentsOf: url)
                let after = try url.resourceValues(forKeys: props)
                guard data.count == size, after.isRegularFile == true, after.isSymbolicLink != true,
                      p.contentModificationDate == after.contentModificationDate else { throw BackupContents.Failure.invalid }
                remaining -= size
                media.append(.init(path: String(rel), bytes: data))
            }
            guard !walkFailed else { throw BackupContents.Failure.invalid }
        }
        let result = BackupContents(version: 1, created: Date(), libraryKey: Data(libraryKey), database: database, media: media)
        try result.validate()
        return result
    }

    static func verifyDB(url: URL, key: [UInt8]) -> Bool {
        var db: OpaquePointer?
        guard Database.openKeyed(path: url.path, key: key, into: &db), let db else { return false }
        defer { sqlite3_close(db) }
        guard Database.readsWithKey(db) else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA quick_check;", -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_text(stmt, 0).map { String(cString: $0) } == "ok"
    }
}
