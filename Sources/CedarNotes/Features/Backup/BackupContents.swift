import Foundation

/// Contents of an authenticated archive; no account tokens or UserDefaults.
struct BackupContents: Codable {
    struct Media: Codable {
        let path: String
        let bytes: Data
    }
    let version: Int
    let created: Date
    let libraryKey: Data
    let database: Data
    let media: [Media]

    static let maximumBytes = 256 * 1024 * 1024
    static let maximumArchiveBytes = 360 * 1024 * 1024

    enum Failure: LocalizedError {
        case unsupported, invalid, tooLarge, libraryExists, keyFailure, invalidDatabase, changedArchive, restoreInterrupted
        var errorDescription: String? {
            switch self {
            case .unsupported: return "This backup format is not supported."
            case .invalid: return "This backup did not verify. Check the recovery key and file."
            case .tooLarge: return "This library exceeds the current 256 MB backup limit. No files were changed."
            case .libraryExists: return "A library already exists. Restore only into a fresh Mac profile."
            case .keyFailure: return "The library key could not be accessed safely."
            case .invalidDatabase: return "The backup database did not reopen with its key."
            case .changedArchive: return "The backup changed after review. Nothing was restored."
            case .restoreInterrupted: return "An earlier restore did not finish. Keep your backup and recovery key. CedarNotes will not create a blank library or remove a key while this is unresolved."
            }
        }
    }

    static func allowed(_ path: String) -> Bool {
        let p = path.split(separator: "/", omittingEmptySubsequences: false)
        guard p.allSatisfy({ part in
            !part.isEmpty && part != "." && part != ".." && !part.hasPrefix(".") &&
            !part.contains("\\") && !part.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }) else { return false }
        func meeting(_ text: Substring) -> Bool {
            text.hasPrefix("meeting-") && text.dropFirst(8).allSatisfy({ $0.isASCII && $0.isNumber }) && text.count > 8
        }
        if p.count == 2 && p[0] == "audio", p[1].hasSuffix(".wav.enc") {
            let stem = p[1].dropLast(8)
            let components = stem.components(separatedBy: "-part")
            return meeting(Substring(components[0])) && components.dropFirst().allSatisfy { $0.range(of: "^(phone-)?[0-9]+$", options: .regularExpression) != nil }
        }
        if p.count == 3 && p[0] == "images", meeting(p[1]) {
            return ["png", "jpg", "jpeg", "heic", "gif", "tiff", "webp"].contains((String(p[2]) as NSString).pathExtension.lowercased())
        }
        return false
    }

    func validate() throws {
        guard version == 1 else { throw Failure.unsupported }
        guard libraryKey.count == 32, !database.isEmpty, media.count <= 10_000 else { throw Failure.invalid }
        var remaining = Self.maximumBytes - database.count
        guard remaining >= 0 else { throw Failure.tooLarge }
        var seen: Set<String> = []
        for item in media {
            guard Self.allowed(item.path), seen.insert(item.path.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw Failure.invalid }
            remaining -= item.bytes.count
            guard remaining >= 0 else { throw Failure.tooLarge }
        }
    }

    func stage(in parent: URL, verify: (URL, [UInt8]) -> Bool) throws -> URL {
        try validate()
        let fm = FileManager.default
        let stage = parent.appendingPathComponent(".cedarnotes-restore-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var staged = false
        defer { if !staged { try? fm.removeItem(at: stage) } }
        let db = stage.appendingPathComponent("cedarnotes.sqlite")
        try database.write(to: db, options: .withoutOverwriting)
        guard verify(db, Array(libraryKey)) else { throw Failure.invalidDatabase }
        for mediaFile in media {
            let path = stage.appendingPathComponent(mediaFile.path)
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try mediaFile.bytes.write(to: path, options: .withoutOverwriting)
        }
        staged = true
        return stage
    }
}
