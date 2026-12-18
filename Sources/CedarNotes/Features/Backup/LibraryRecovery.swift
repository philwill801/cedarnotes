import CryptoKit
import CSQLCipher
import Darwin
import Foundation

/// An opt-in local copy of the existing key only, encrypted with a random code
/// kept by the user. Never creates, updates or reads a Keychain item itself.
enum LibraryRecovery {
    enum Failure: Error { case invalid, conflict, busy, io }
    enum Configuration { case absent, present, unavailable }
    private static let header = Data("CEDARNOTES-KEY-RECOVERY-v1\n".utf8)
    static let fileName = "library-key-recovery.cedarkey"
    private static var expectedLength: Int { header.count + 60 }

    static func configuration(in root: URL) -> Configuration {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(fileName).path)
            return attributes[.type] as? FileAttributeType == .typeRegular ? .present : .unavailable
        } catch {
            return isMissing(error) ? .absent : .unavailable
        }
    }

    static func newCode() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
    }

    static func isValidCode(_ code: String) -> Bool { keyFromCode(code) != nil }

    private static func keyFromCode(_ code: String) -> SymmetricKey? {
        let text = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count == 44, let raw = Data(base64Encoded: text), raw.count == 32,
              raw.base64EncodedString() == text else { return nil }
        return SymmetricKey(data: raw)
    }

    static func unlock(code: String, in root: URL) throws -> [UInt8] {
        let key = try decode(read(root.appendingPathComponent(fileName)), code: code)
        guard verifiesEncryptedLibrary(root.appendingPathComponent("cedarnotes.sqlite"), key: key) else { throw Failure.invalid }
        return key
    }

    /// The caller supplies a consistent encrypted SQLite snapshot from the already
    /// authorized live database, not an uncheckpointed copy of its files.
    static func create(code: String, existingKey: [UInt8], verifiedSnapshot: URL, in root: URL) throws {
        let fm = FileManager.default
        guard existingKey.count == 32, let protectingKey = keyFromCode(code),
              verifiesEncryptedLibrary(verifiedSnapshot, key: existingKey),
              let box = try AES.GCM.seal(Data(existingKey), using: protectingKey, authenticating: header).combined else { throw Failure.invalid }
        let destination = root.appendingPathComponent(fileName)
        let temp = root.appendingPathComponent(".cedar-recovery-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let file = temp.appendingPathComponent("sealed")
        try (header + box).write(to: file, options: .withoutOverwriting)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        guard try decode(read(file), code: code) == existingKey else { throw Failure.invalid }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.synchronize()
        let result = file.path.withCString { source in destination.path.withCString { target in Darwin.link(source, target) } }
        guard result == 0 else { throw Failure.conflict }
    }

    private static func decode(_ bytes: Data, code: String) throws -> [UInt8] {
        guard let protectingKey = keyFromCode(code), bytes.count == expectedLength, bytes.starts(with: header) else { throw Failure.invalid }
        let key = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes.dropFirst(header.count)), using: protectingKey, authenticating: header)
        guard key.count == 32 else { throw Failure.invalid }
        return Array(key)
    }

    private static func read(_ url: URL) throws -> Data {
        let fd = url.path.withCString { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK) }
        guard fd >= 0 else { throw Failure.io }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size == expectedLength else { throw Failure.invalid }
        guard let data = try file.read(upToCount: expectedLength + 1), data.count == expectedLength else { throw Failure.invalid }
        return data
    }

    static func verifiesEncryptedLibrary(_ file: URL, key: [UInt8]) -> Bool {
        let fm = FileManager.default
        guard key.count == 32, let audit = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              audit.isRegularFile == true, audit.isSymbolicLink == false,
              ["-wal", "-shm", "-journal", ".encrypted"].allSatisfy({ suffix in
                  do { _ = try fm.attributesOfItem(atPath: file.path + suffix); return false }
                  catch { return isMissing(error) }
              }) else { return false }
        guard let fd = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? fd.close() }
        guard let prefix = try? fd.read(upToCount: 16), prefix.count == 16,
              prefix != Data("SQLite format 3\0".utf8) else { return false }
        var db: OpaquePointer?
        let result = sqlite3_open_v2(file.absoluteString + "?mode=ro&immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        defer { if let db { sqlite3_close(db) } }
        guard result == SQLITE_OK, let db, sqlite3_key(db, key, Int32(key.count)) == SQLITE_OK else { return false }
        func verifiedQuery(_ sql: String, value: String) -> Bool {
            var statement: OpaquePointer?
            defer { if let statement { sqlite3_finalize(statement) } }
            return sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK && sqlite3_step(statement) == SQLITE_ROW &&
                sqlite3_column_text(statement, 0).map { String(cString: $0) } == value && sqlite3_step(statement) == SQLITE_DONE
        }
        return verifiedQuery("PRAGMA quick_check;", value: "ok") &&
            verifiedQuery("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='meetings';", value: "1")
    }

    private static func isMissing(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)
    }
}
