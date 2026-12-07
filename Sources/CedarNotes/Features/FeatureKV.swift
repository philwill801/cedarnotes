import Foundation
import CSQLCipher

private let KV_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Small encrypted key/value store inside the app database, shared by the feature
/// areas. Values are strings (usually JSON). One table: feature_kv(area, k, v).
enum FeatureKV {
    private nonisolated(unsafe) static var ready = false
    private static let lock = NSLock()

    private static func ensure() {
        lock.lock(); defer { lock.unlock() }
        guard !ready else { return }
        Database.shared.exec("CREATE TABLE IF NOT EXISTS feature_kv (area TEXT NOT NULL, k TEXT NOT NULL, v TEXT NOT NULL, PRIMARY KEY(area, k));")
        ready = true
    }

    static func set(_ area: String, _ key: String, _ value: String) {
        ensure()
        let stmt = Database.shared.prepare("INSERT OR REPLACE INTO feature_kv (area, k, v) VALUES (?, ?, ?);")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, area, -1, KV_TRANSIENT)
        sqlite3_bind_text(stmt, 2, key, -1, KV_TRANSIENT)
        sqlite3_bind_text(stmt, 3, value, -1, KV_TRANSIENT)
        sqlite3_step(stmt)
    }

    static func get(_ area: String, _ key: String) -> String? {
        ensure()
        let stmt = Database.shared.prepare("SELECT v FROM feature_kv WHERE area = ? AND k = ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, area, -1, KV_TRANSIENT)
        sqlite3_bind_text(stmt, 2, key, -1, KV_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: c)
    }

    static func delete(_ area: String, _ key: String) {
        ensure()
        let stmt = Database.shared.prepare("DELETE FROM feature_kv WHERE area = ? AND k = ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, area, -1, KV_TRANSIENT)
        sqlite3_bind_text(stmt, 2, key, -1, KV_TRANSIENT)
        sqlite3_step(stmt)
    }

    /// All (key, value) pairs in an area whose key starts with `prefix`, sorted by key.
    static func list(_ area: String, prefix: String = "") -> [(String, String)] {
        ensure()
        let stmt = Database.shared.prepare("SELECT k, v FROM feature_kv WHERE area = ? ORDER BY k;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, area, -1, KV_TRANSIENT)
        var out: [(String, String)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let k = sqlite3_column_text(stmt, 0), let v = sqlite3_column_text(stmt, 1) else { continue }
            let key = String(cString: k)
            if key.hasPrefix(prefix) { out.append((key, String(cString: v))) }
        }
        return out
    }

    // Codable convenience
    static func setJSON<T: Encodable>(_ area: String, _ key: String, _ value: T) {
        if let d = try? JSONEncoder().encode(value), let s = String(data: d, encoding: .utf8) { set(area, key, s) }
    }
    static func getJSON<T: Decodable>(_ area: String, _ key: String, as type: T.Type) -> T? {
        guard let s = get(area, key), let d = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
}
