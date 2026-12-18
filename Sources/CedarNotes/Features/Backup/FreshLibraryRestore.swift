import Foundation

/// Restore before the application's library singleton or Keychain creator is opened.
enum FreshLibraryRestore {
    static func install(contents: BackupContents, target: URL,
                        addKeyIfAbsent: ([UInt8]) -> Bool, removeKeyIfEqual: ([UInt8]) -> Bool,
                        verify: (URL, [UInt8]) -> Bool) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: target.path) else { throw BackupContents.Failure.libraryExists }
        let parent = target.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = try contents.stage(in: parent, verify: verify)
        defer { try? fm.removeItem(at: stage) }
        let key = Array(contents.libraryKey)
        guard addKeyIfAbsent(key) else { throw BackupContents.Failure.keyFailure }
        do {
            // Foundation's move fails rather than replacing an existing target.
            try fm.moveItem(at: stage, to: target)
        } catch {
            guard removeKeyIfEqual(key) else { throw BackupContents.Failure.keyFailure }
            throw error
        }
    }
}
