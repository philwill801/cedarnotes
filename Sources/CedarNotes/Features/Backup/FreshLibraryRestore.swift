import Foundation

/// Restore before the application's library singleton or Keychain creator is opened.
enum FreshLibraryRestore {
    static func install(contents: BackupContents, target: URL,
                        addKeyIfAbsent: ([UInt8]) -> Bool, removeKeyIfEqual: ([UInt8]) -> Bool,
                        verify: (URL, [UInt8]) -> Bool,
                        publish: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: target.path) else { throw BackupContents.Failure.libraryExists }
        guard !FreshRestoreJournal.isPending(for: target) else { throw BackupContents.Failure.restoreInterrupted }
        let parent = target.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = try contents.stage(in: parent, verify: verify)
        defer { try? fm.removeItem(at: stage) }
        // Write and reserve the marker before accessing Keychain. A killed process
        // can't leave an orphan key that the next launch silently uses for a new DB.
        try FreshRestoreJournal.begin(for: target)
        let key = Array(contents.libraryKey)
        guard addKeyIfAbsent(key) else {
            _ = FreshRestoreJournal.clear(for: target)
            throw BackupContents.Failure.keyFailure
        }
        do {
            // Foundation's move fails rather than replacing an existing target.
            try publish(stage, target)
        } catch {
            guard removeKeyIfEqual(key) else { throw BackupContents.Failure.restoreInterrupted }
            _ = FreshRestoreJournal.clear(for: target)
            throw error
        }
        // Failure to remove an empty marker after committing does not mean the
        // atomically published library should be undone or its key removed.
        _ = FreshRestoreJournal.clear(for: target)
    }
}
