import Foundation
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

/// Empty, private marker for the interval in which fresh restore can have put
/// its key in Keychain without having published its verified library. Never
/// writes a key, a code, a library path, or an archive identity into the marker.
enum FreshRestoreJournal {
    private static func marker(for target: URL) -> URL {
        target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).restore-in-progress", isDirectory: true)
    }

    static func isPending(for target: URL) -> Bool {
        let path = marker(for: target).path
        // lstat counts a dangling link as an occupied marker. Unknown I/O errors
        // are not permission to create a new library.
        var state = stat()
        let rc = path.withCString { lstat($0, &state) }
        return rc == 0 || errno != ENOENT
    }

    static func begin(for target: URL) throws {
        let rc = marker(for: target).path.withCString { mkdir($0, 0o700) }
        guard rc == 0 else {
            if errno == EEXIST { throw BackupContents.Failure.restoreInterrupted }
            throw BackupContents.Failure.invalid
        }
    }

    /// Only remove our empty marker. Unexpected contents are never deleted.
    static func clear(for target: URL) -> Bool {
        let rc = marker(for: target).path.withCString { rmdir($0) }
        return rc == 0 || errno == ENOENT
    }
}
