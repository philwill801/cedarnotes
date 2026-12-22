import Foundation
import CSQLCipher

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct Meeting: Identifiable, Hashable {
    let id: Int64
    var startedAt: Date
    var endedAt: Date?
    var appName: String
    var title: String
    var summary: String
    var status: String // "recording", "done"
}

struct Segment: Identifiable, Hashable {
    let id: Int64
    let meetingId: Int64
    var t: TimeInterval // seconds relative to meeting start
    var channel: String // "You", "Others", or "Speaker N"
    var text: String
}

struct SearchHit: Identifiable, Hashable {
    let id: Int64
    let meetingId: Int64
    let meetingTitle: String
    let meetingStartedAt: Date
    let channel: String
    let t: TimeInterval
    let snippet: String
}

final class Database {
    static let shared = Database()
    private var db: OpaquePointer?
    private var openedEncryptionKey: [UInt8]?
    var isOpen: Bool { db != nil }

    private init() {
        LaunchLog.log("Database init: open")
        let dir = Database.storageDirectory()
        guard case .absent = LibraryRecovery.configuration(in: dir) else { return }
        if FreshRestoreJournal.isPending(for: dir) {
            openPendingRestoreIfVerified(in: dir)
            return
        }
        if FileManager.default.fileExists(atPath: UpdateSwapScript.rollbackFolder(for: Bundle.main.bundleURL).path) {
            // A future in-app swap left the previous app on disk. A new build
            // may open a verified encrypted library, but cannot create a store
            // or convert an unverified legacy file while it is being tried.
            guard let key = DatabaseKey.readOriginalForRecovery(), openRecoveredLibrary(using: key) else {
                LaunchLog.log("Update startup: original library not verified; previous app retained")
                return
            }
            return
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("cedarnotes.sqlite").path
        guard let key = DatabaseKey.loadOrCreate() else {
            LaunchLog.log("database key unavailable; refusing to open the database unencrypted")
            db = nil
            return
        }
        if FreshRestoreJournal.isPending(for: dir) {
            openPendingRestoreIfVerified(in: dir)
            return
        }
        let existed = FileManager.default.fileExists(atPath: path)
        guard Database.openKeyed(path: path, key: key, into: &db) else {
            NSLog("CedarNotes: failed to open database at \(path)")
            db = nil
            return
        }
        if existed, !Database.readsWithKey(db) {
            // A pre-encryption plaintext database: export into an encrypted file
            // and swap. If it reads as neither keyed nor plaintext, refuse.
            sqlite3_close(db)
            db = nil
            guard Database.migratePlaintextToEncrypted(path: path, key: key),
                  Database.openKeyed(path: path, key: key, into: &db),
                  Database.readsWithKey(db) else {
                if let db { sqlite3_close(db) }
                db = nil
                NSLog("CedarNotes: existing database is not readable (wrong key or corrupt); leaving it untouched")
                return
            }
            NSLog("CedarNotes: migrated plaintext database to encrypted storage")
        }
        finishOpen(using: key)
    }

    /// Called only by the locked startup path, on its single background lane.
    /// Never creates a DB or attempts a plaintext conversion for a recovery key.
    func openRecoveredLibrary(using key: [UInt8]) -> Bool {
        guard db == nil else { return false }
        let file = Database.storageDirectory().appendingPathComponent("cedarnotes.sqlite")
        guard LibraryRecovery.verifiesEncryptedLibrary(file, key: key) else { return false }
        var h: OpaquePointer?
        let rc = sqlite3_open_v2(file.path, &h, SQLITE_OPEN_READWRITE, nil)
        guard rc == SQLITE_OK, let h, sqlite3_key(h, key, Int32(key.count)) == SQLITE_OK,
              Database.readsWithKey(h) else {
            if let h { sqlite3_close(h) }
            return false
        }
        db = h
        finishOpen(using: key)
        return true
    }

    private func openPendingRestoreIfVerified(in dir: URL) {
        let file = dir.appendingPathComponent("cedarnotes.sqlite")
        // A durable-looking target may be a completed rename with only marker
        // cleanup pending. It still needs the original Keychain key and a
        // read-only encrypted DB verification before any read-write open.
        guard FileManager.default.fileExists(atPath: file.path),
              let key = DatabaseKey.readOriginalForRecovery(), openRecoveredLibrary(using: key) else {
            LaunchLog.log("Restore startup held; no verified installed library")
            return
        }
    }

    private func finishOpen(using key: [UInt8]) {
        openedEncryptionKey = key
        DatabaseKey.cacheVerifiedSessionKey(key)
        exec("PRAGMA foreign_keys = ON;")
        migrate()
        LaunchLog.log("Database init: open ok")
    }

    /// Reads the key already verified by this live database, never prompts or generates a key.
    func stageRecoverySnapshot(to destination: URL) throws -> [UInt8] {
        guard let key = openedEncryptionKey else { throw LibraryRecovery.Failure.invalid }
        try copyForBackup(to: destination, key: key)
        return key
    }

    /// A missing Keychain item is not permission to make an unreadable
    /// encrypted library look new. Inspect backing storage without writes.
    static func canCreateLibraryKey() -> Bool { canCreateLibraryKey(in: storageDirectory()) }

    static func canCreateLibraryKey(in dir: URL) -> Bool {
        guard !FreshRestoreJournal.isPending(for: dir) else { return false }
        let file = dir.appendingPathComponent("cedarnotes.sqlite")
        do {
            // attributesOfItem does not silently collapse filesystem errors
            // into "missing" and lets us reject nonregular files/symlinks.
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular else { return false }
            // Only a legacy, independently readable plaintext DB qualifies.
            // immutable=1 prevents SQLite from creating/altering WAL/SHM.
            // Block out-of-band or pending sidecars rather than ignoring them.
            guard sidecarsAreAbsent(file) else { return false }
            let fd = try FileHandle(forReadingFrom: file)
            defer { try? fd.close() }
            guard try fd.read(upToCount: 16) == Data("SQLite format 3\0".utf8) else { return false }
            var h: OpaquePointer?
            let uri = file.absoluteString + "?mode=ro&immutable=1"
            let result = sqlite3_open_v2(uri, &h, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
            defer { if let h { sqlite3_close(h) } }
            guard result == SQLITE_OK, let h else { return false }
            var stmt: OpaquePointer?
            defer { if let stmt { sqlite3_finalize(stmt) } }
            guard sqlite3_prepare_v2(h, "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='meetings';", -1, &stmt, nil) == SQLITE_OK,
                  let stmt, sqlite3_step(stmt) == SQLITE_ROW else { return false }
            return sqlite3_column_int(stmt, 0) == 1
        } catch {
            guard isMissingStorage(error), sidecarsAreAbsent(file) else { return false }
            // A library interrupted before its DB was restored may still
            // contain encrypted audio or recovery files. Keep their key safe.
            do {
                let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
                return entries.isEmpty
            } catch {
                return isMissingStorage(error)
            }
        }
    }

    private static func isMissingStorage(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == NSCocoaErrorDomain &&
            (e.code == NSFileNoSuchFileError || e.code == NSFileReadNoSuchFileError)
    }

    private static func sidecarsAreAbsent(_ file: URL) -> Bool {
        for suffix in ["-wal", "-shm", "-journal", ".encrypted"] {
            do {
                _ = try FileManager.default.attributesOfItem(atPath: file.path + suffix)
                return false
            } catch {
                if !isMissingStorage(error) { return false }
            }
        }
        return true
    }

    /// Open with the encryption key applied. Any later statement verifies it.
    static func openKeyed(path: String, key: [UInt8], into handle: inout OpaquePointer?) -> Bool {
        var h: OpaquePointer?
        guard sqlite3_open(path, &h) == SQLITE_OK, let h else { return false }
        guard sqlite3_key(h, key, Int32(key.count)) == SQLITE_OK else {
            sqlite3_close(h)
            return false
        }
        handle = h
        return true
    }

    /// Consistent SQLite snapshot to a fresh encrypted scratch database.
    func copyForBackup(to url: URL, key: [UInt8]) throws {
        guard let db else { throw CocoaError(.fileReadNoPermission) }
        var dst: OpaquePointer?
        guard Self.openKeyed(path: url.path, key: key, into: &dst), let dst else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(dst) }
        guard let copy = sqlite3_backup_init(dst, "main", db, "main") else { throw CocoaError(.fileWriteUnknown) }
        let copied = sqlite3_backup_step(copy, -1)
        let finished = sqlite3_backup_finish(copy)
        guard copied == SQLITE_DONE, finished == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }

    /// True when the key actually unlocks the file (wrong key / plaintext fails).
    static func readsWithKey(_ handle: OpaquePointer?) -> Bool {
        sqlite3_exec(handle, "SELECT count(*) FROM sqlite_master;", nil, nil, nil) == SQLITE_OK
    }

    /// Migrate a pre-encryption plaintext database file to encrypted storage.
    /// Opens the plaintext file, attaches a fresh encrypted target, exports,
    /// then swaps files. The plaintext original is replaced only after the
    /// encrypted copy verifies.
    static func migratePlaintextToEncrypted(path: String, key: [UInt8]) -> Bool {
        var src: OpaquePointer?
        guard sqlite3_open(path, &src) == SQLITE_OK, let src else { return false }
        // Must be readable with NO key, i.e. genuinely plaintext.
        guard sqlite3_exec(src, "SELECT count(*) FROM sqlite_master;", nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(src)
            return false
        }
        let tmpPath = path + ".encrypted"
        try? FileManager.default.removeItem(atPath: tmpPath)
        let escapedPath = tmpPath.replacingOccurrences(of: "'", with: "''")
        let keyLit = DatabaseKey.hexLiteral(key)
        var ok = sqlite3_exec(src, "ATTACH DATABASE '\(escapedPath)' AS encrypted KEY \(keyLit);", nil, nil, nil) == SQLITE_OK
        if ok { ok = sqlite3_exec(src, "SELECT sqlcipher_export('encrypted');", nil, nil, nil) == SQLITE_OK }
        if ok { ok = sqlite3_exec(src, "DETACH DATABASE encrypted;", nil, nil, nil) == SQLITE_OK }
        sqlite3_close(src)
        guard ok else {
            try? FileManager.default.removeItem(atPath: tmpPath)
            return false
        }
        // Verify the encrypted copy with the key before swapping.
        var verify: OpaquePointer?
        guard Database.openKeyed(path: tmpPath, key: key, into: &verify), Database.readsWithKey(verify) else {
            if let verify { sqlite3_close(verify) }
            try? FileManager.default.removeItem(atPath: tmpPath)
            return false
        }
        sqlite3_close(verify)
        do {
            try FileManager.default.replaceItemAt(URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: tmpPath))
        } catch {
            try? FileManager.default.removeItem(atPath: tmpPath)
            return false
        }
        return true
    }

    static func storageDirectory() -> URL {
        // Test/CI override: keep self-test data out of the real library.
        if let override = ProcessInfo.processInfo.environment["CEDARNOTES_DB_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("CedarNotes", isDirectory: true)
    }

    static func audioDirectory() -> URL {
        let dir = storageDirectory().appendingPathComponent("audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func exec(_ sql: String) {
        var err: UnsafeMutablePointer<Int8>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            if let err { NSLog("CedarNotes DB error: \(String(cString: err)) for \(sql)") }
            sqlite3_free(err)
        }
    }

    private func migrate() {
        exec("""
        CREATE TABLE IF NOT EXISTS meetings (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            started_at REAL NOT NULL,
            ended_at REAL,
            app_name TEXT NOT NULL DEFAULT '',
            title TEXT NOT NULL DEFAULT '',
            summary TEXT NOT NULL DEFAULT '',
            status TEXT NOT NULL DEFAULT 'recording'
        );
        """)
        exec("ALTER TABLE meetings ADD COLUMN deleted_at REAL;")  // soft delete (Library); error if present is harmless
        exec("""
        CREATE TABLE IF NOT EXISTS segments (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            meeting_id INTEGER NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
            t REAL NOT NULL,
            channel TEXT NOT NULL,
            text TEXT NOT NULL
        );
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS audio_segment_clock (
            segment_id INTEGER PRIMARY KEY REFERENCES segments(id) ON DELETE CASCADE
        );
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_segments_meeting ON segments(meeting_id, t);")
        exec("""
        CREATE VIRTUAL TABLE IF NOT EXISTS segments_fts USING fts5(
            text,
            content='segments',
            content_rowid='id'
        );
        """)
        exec("""
        CREATE TRIGGER IF NOT EXISTS segments_ai AFTER INSERT ON segments BEGIN
            INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
        END;
        """)
        exec("""
        CREATE TRIGGER IF NOT EXISTS segments_ad AFTER DELETE ON segments BEGIN
            INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
        END;
        """)
        exec("""
        CREATE TRIGGER IF NOT EXISTS segments_au AFTER UPDATE ON segments BEGIN
            INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
            INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
        END;
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS speakers (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            meeting_id INTEGER NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
            label TEXT NOT NULL,
            display_name TEXT NOT NULL DEFAULT ''
        );
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS entities (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            meeting_id INTEGER NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
            kind TEXT NOT NULL,
            name TEXT NOT NULL,
            UNIQUE(meeting_id, kind, name)
        );
        """)
    }

    @discardableResult
    func createMeeting(appName: String, title: String) -> Int64 {
        let stmt = prepare("INSERT INTO meetings (started_at, app_name, title, status) VALUES (?, ?, ?, 'recording');")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
        bindText(stmt, 2, appName)
        bindText(stmt, 3, title)
        if sqlite3_step(stmt) != SQLITE_DONE { NSLog("CedarNotes: createMeeting failed") }
        return sqlite3_last_insert_rowid(db)
    }

    func createAudioMeeting(title: String, source: String = RecordedAudioSource.speakerphone) -> Int64? {
        let stmt = prepare("INSERT INTO meetings (started_at, app_name, title, status) VALUES (?, ?, ?, 'recording') RETURNING id;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
        bindText(stmt, 2, source)
        bindText(stmt, 3, title)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let id = sqlite3_column_int64(stmt, 0)
        guard sqlite3_step(stmt) == SQLITE_DONE else { return nil }
        return id
    }

    /// Set when a call really ended (used to close out calls a quit or crash left open).
    func setEnded(id: Int64, at date: Date) {
        let stmt = prepare("UPDATE meetings SET ended_at = ?, status = 'done' WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 2, id)
        sqlite3_step(stmt)
    }

    /// Split a finished call in two at `at` seconds into it (two back-to-back calls recorded as one).
    /// The second part becomes a new call. Both summaries are cleared so they can be rewritten.
    /// Returns the new call's id, or nil when the split point is not inside the call.
    @discardableResult
    func splitMeeting(id: Int64, at seconds: TimeInterval) -> Int64? {
        guard seconds > 0, let m = meetings().first(where: { $0.id == id }) else { return nil }
        let end = m.endedAt ?? m.startedAt.addingTimeInterval(segments(meetingId: id).map { $0.t }.max() ?? 0)
        let cut = m.startedAt.addingTimeInterval(seconds)
        guard cut < end else { return nil }
        let newId = createMeeting(appName: m.appName, title: m.title + " (part 2)")
        exec("UPDATE meetings SET started_at = \(cut.timeIntervalSince1970), ended_at = \(end.timeIntervalSince1970), status = 'done', summary = '' WHERE id = \(newId);")
        exec("UPDATE segments SET meeting_id = \(newId), t = t - \(seconds) WHERE meeting_id = \(id) AND t >= \(seconds);")
        exec("UPDATE meetings SET ended_at = \(cut.timeIntervalSince1970), summary = '' WHERE id = \(id);")
        return newId
    }

    /// Put a finished call back to recording so more can be added to the same note.
    func reopenMeeting(id: Int64) {
        let stmt = prepare("UPDATE meetings SET ended_at = NULL, status = 'recording' WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        sqlite3_step(stmt)
    }

    func endMeeting(id: Int64) {
        let stmt = prepare("UPDATE meetings SET ended_at = ?, status = 'done' WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 2, id)
        sqlite3_step(stmt)
    }

    func addSegment(meetingId: Int64, t: TimeInterval, channel: String, text: String) {
        let stmt = prepare("INSERT INTO segments (meeting_id, t, channel, text) VALUES (?, ?, ?, ?);")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, meetingId)
        sqlite3_bind_double(stmt, 2, t)
        bindText(stmt, 3, channel)
        bindText(stmt, 4, text)
        if sqlite3_step(stmt) != SQLITE_DONE { NSLog("CedarNotes: addSegment failed") }
    }

    /// All-or-nothing insert for the separate phone flow. Never overwrite edits.
    func saveAudioTranscriptIfEmpty(meetingID: Int64, rows: [PhoneTranscriptRow]) -> Bool {
        guard !rows.isEmpty, sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return false }
        var committed = false
        defer { if !committed { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) } }
        guard segments(meetingId: meetingID).isEmpty else { return false }
        let stmt = prepare("INSERT INTO segments (meeting_id, t, channel, text) SELECT ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM meetings WHERE id = ? AND app_name IN (?, ?) AND status = 'done' AND deleted_at IS NULL);")
        let clock = prepare("INSERT INTO audio_segment_clock(segment_id) VALUES (?);")
        defer { sqlite3_finalize(stmt); sqlite3_finalize(clock) }
        for row in rows {
            guard row.seconds.isFinite, row.seconds >= 0 else { return false }
            sqlite3_bind_int64(stmt, 1, meetingID)
            sqlite3_bind_double(stmt, 2, row.seconds)
            bindText(stmt, 3, row.speaker)
            bindText(stmt, 4, row.text)
            sqlite3_bind_int64(stmt, 5, meetingID)
            bindText(stmt, 6, RecordedAudioSource.speakerphone)
            bindText(stmt, 7, RecordedAudioSource.imported)
            guard sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db) == 1 else { return false }
            if row.hasReliableAudioTime {
                sqlite3_bind_int64(clock, 1, sqlite3_last_insert_rowid(db))
                guard sqlite3_step(clock) == SQLITE_DONE else { return false }
                sqlite3_reset(clock)
            }
            sqlite3_reset(stmt)
        }
        committed = sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK
        return committed
    }

    func reliableAudioSegmentIDs(meetingID: Int64) -> Set<Int64> {
        let stmt = prepare("SELECT s.id FROM segments s JOIN audio_segment_clock a ON a.segment_id=s.id WHERE s.meeting_id=?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, meetingID)
        var ids: Set<Int64> = []
        while sqlite3_step(stmt) == SQLITE_ROW { ids.insert(sqlite3_column_int64(stmt, 0)) }
        return ids
    }

    func updateSegmentLabel(id: Int64, to label: String) {
        let stmt = prepare("UPDATE segments SET channel = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, label)
        sqlite3_bind_int64(stmt, 2, id)
        sqlite3_step(stmt)
    }

    func relabelSegments(meetingId: Int64, from: String, to: String) {
        let stmt = prepare("UPDATE segments SET channel = ? WHERE meeting_id = ? AND channel = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, to)
        sqlite3_bind_int64(stmt, 2, meetingId)
        bindText(stmt, 3, from)
        sqlite3_step(stmt)
    }

    func setTitle(meetingId: Int64, title: String) {
        let stmt = prepare("UPDATE meetings SET title = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, title)
        sqlite3_bind_int64(stmt, 2, meetingId)
        sqlite3_step(stmt)
    }

    func setSummary(meetingId: Int64, summary: String) {
        let stmt = prepare("UPDATE meetings SET summary = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, summary)
        sqlite3_bind_int64(stmt, 2, meetingId)
        sqlite3_step(stmt)
    }

    /// Replace a meeting's extracted entities (people / organizations).
    func setEntities(meetingId: Int64, people: [String], organizations: [String]) {
        let del = prepare("DELETE FROM entities WHERE meeting_id = ?;")
        sqlite3_bind_int64(del, 1, meetingId)
        sqlite3_step(del)
        sqlite3_finalize(del)
        for (kind, names) in [("person", people), ("organization", organizations)] {
            for name in names {
                let stmt = prepare("INSERT OR IGNORE INTO entities (meeting_id, kind, name) VALUES (?, ?, ?);")
                sqlite3_bind_int64(stmt, 1, meetingId)
                bindText(stmt, 2, kind)
                bindText(stmt, 3, name)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
    }

    /// A meeting's extracted entities, people first then organizations, each in stored order.
    func entities(meetingId: Int64) -> (people: [String], organizations: [String]) {
        var people: [String] = []
        var organizations: [String] = []
        let stmt = prepare("SELECT kind, name FROM entities WHERE meeting_id = ? ORDER BY id;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, meetingId)
        while sqlite3_step(stmt) == SQLITE_ROW {
            let kind = columnText(stmt, 0)
            let name = columnText(stmt, 1)
            if kind == "person" { people.append(name) } else if kind == "organization" { organizations.append(name) }
        }
        return (people, organizations)
    }

    func trashedMeetings() -> [(Meeting, Date)] {
        let stmt = prepare("SELECT id, started_at, ended_at, app_name, title, summary, status, deleted_at FROM meetings WHERE deleted_at IS NOT NULL ORDER BY deleted_at DESC;")
        defer { sqlite3_finalize(stmt) }
        var out: [(Meeting, Date)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let ended: Date? = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
            out.append((Meeting(id: sqlite3_column_int64(stmt, 0), startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                                endedAt: ended, appName: columnText(stmt, 3), title: columnText(stmt, 4),
                                summary: columnText(stmt, 5), status: columnText(stmt, 6)),
                        Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))))
        }
        return out
    }

    /// Soft delete (Trash) when `at` is set; restore when nil.
    func setDeleted(id: Int64, at: Date?) {
        let stmt = prepare("UPDATE meetings SET deleted_at = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        if let at { sqlite3_bind_double(stmt, 1, at.timeIntervalSince1970) } else { sqlite3_bind_null(stmt, 1) }
        sqlite3_bind_int64(stmt, 2, id)
        sqlite3_step(stmt)
    }

    func setSegmentText(id: Int64, text: String) {
        let stmt = prepare("UPDATE segments SET text = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, text)
        sqlite3_bind_int64(stmt, 2, id)
        sqlite3_step(stmt)
    }

    func deleteSegment(id: Int64) {
        let stmt = prepare("DELETE FROM segments WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        sqlite3_step(stmt)
    }

    /// Remove every transcript segment of calls that started before `cutoff` (summaries stay).
    @discardableResult
    func deleteSegments(startedBefore cutoff: Date) -> [Int64] {
        let sel = prepare("SELECT DISTINCT m.id FROM meetings m JOIN segments s ON s.meeting_id = m.id WHERE m.started_at < ? AND m.status != 'recording';")
        sqlite3_bind_double(sel, 1, cutoff.timeIntervalSince1970)
        var ids: [Int64] = []
        while sqlite3_step(sel) == SQLITE_ROW { ids.append(sqlite3_column_int64(sel, 0)) }
        sqlite3_finalize(sel)
        for id in ids {
            let d = prepare("DELETE FROM segments WHERE meeting_id = ?;")
            sqlite3_bind_int64(d, 1, id)
            sqlite3_step(d)
            sqlite3_finalize(d)
        }
        return ids
    }

    func deleteMeeting(id: Int64) {
        let stmt = prepare("DELETE FROM meetings WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        sqlite3_step(stmt)
    }

    /// Create an already-finished meeting from an import (Granola/Zoom/notes).
    @discardableResult
    func createImportedMeeting(title: String, appName: String, startedAt: Date, endedAt: Date?) -> Int64 {
        let stmt = prepare("INSERT INTO meetings (started_at, ended_at, app_name, title, status) VALUES (?, ?, ?, ?, 'done');")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, startedAt.timeIntervalSince1970)
        if let endedAt {
            sqlite3_bind_double(stmt, 2, endedAt.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 2)
        }
        bindText(stmt, 3, appName)
        bindText(stmt, 4, title)
        sqlite3_step(stmt)
        return sqlite3_last_insert_rowid(db)
    }

    /// True when a meeting with the same title and start (within a minute) exists.
    func meetingExists(title: String, startedAt: Date) -> Bool {
        let stmt = prepare("SELECT COUNT(*) FROM meetings WHERE title = ? AND ABS(started_at - ?) < 60;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, title)
        sqlite3_bind_double(stmt, 2, startedAt.timeIntervalSince1970)
        return sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_int(stmt, 0) > 0
    }

    func meetings() -> [Meeting] {
        let stmt = prepare("SELECT id, started_at, ended_at, app_name, title, summary, status FROM meetings WHERE deleted_at IS NULL ORDER BY started_at DESC;")
        defer { sqlite3_finalize(stmt) }
        var out: [Meeting] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let started = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
            let ended: Date? = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
            out.append(Meeting(
                id: id,
                startedAt: started,
                endedAt: ended,
                appName: columnText(stmt, 3),
                title: columnText(stmt, 4),
                summary: columnText(stmt, 5),
                status: columnText(stmt, 6)
            ))
        }
        return out
    }

    func segments(meetingId: Int64) -> [Segment] {
        let stmt = prepare("SELECT id, meeting_id, t, channel, text FROM segments WHERE meeting_id = ? ORDER BY t, id;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, meetingId)
        var out: [Segment] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(Segment(
                id: sqlite3_column_int64(stmt, 0),
                meetingId: sqlite3_column_int64(stmt, 1),
                t: sqlite3_column_double(stmt, 2),
                channel: columnText(stmt, 3),
                text: columnText(stmt, 4)
            ))
        }
        return out
    }

    func transcript(meetingId: Int64) -> String {
        segments(meetingId: meetingId).map { seg in
            "[\(Database.formatClock(seg.t))] \(seg.channel): \(seg.text)"
        }.joined(separator: "\n")
    }

    func search(_ query: String, limit: Int = 50) -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let terms = trimmed.split { $0 == " " || $0 == "\n" }.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let match = terms.joined(separator: " ")
        let sql = """
        SELECT s.id, s.meeting_id, m.title, m.started_at, s.channel, s.t,
               snippet(segments_fts, 0, '[', ']', '…', 12)
        FROM segments_fts
        JOIN segments s ON s.id = segments_fts.rowid
        JOIN meetings m ON m.id = s.meeting_id
        WHERE segments_fts MATCH ? AND m.deleted_at IS NULL
        ORDER BY rank
        LIMIT ?;
        """
        let stmt = prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, match)
        sqlite3_bind_int(stmt, 2, Int32(limit))
        var out: [SearchHit] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(SearchHit(
                id: sqlite3_column_int64(stmt, 0),
                meetingId: sqlite3_column_int64(stmt, 1),
                meetingTitle: columnText(stmt, 2),
                meetingStartedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3)),
                channel: columnText(stmt, 4),
                t: sqlite3_column_double(stmt, 5),
                snippet: columnText(stmt, 6)
            ))
        }
        return out
    }

    static func formatClock(_ t: TimeInterval) -> String {
        let total = max(0, Int(t))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    // MARK: - helpers

    func prepare(_ sql: String) -> OpaquePointer? {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            NSLog("CedarNotes: prepare failed: \(sql)")
        }
        return stmt
    }

    func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
    }

    func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: c)
    }
}
