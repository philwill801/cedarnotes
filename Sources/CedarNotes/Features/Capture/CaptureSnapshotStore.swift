import Foundation
import CryptoKit
import CoreGraphics

/// Near-duplicate detection for screenshots using a 64-bit average hash.
enum SnapshotHash {
    /// 8x8 grayscale average hash of the image, nil when it cannot be drawn.
    static func averageHash(_ image: CGImage) -> UInt64? {
        let w = 8, h = 8
        var pixels = [UInt8](repeating: 0, count: w * h)
        let space = CGColorSpaceCreateDeviceGray()
        let ok: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: space,
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        let mean = pixels.reduce(0) { $0 + Int($1) } / pixels.count
        var bits: UInt64 = 0
        for (i, p) in pixels.enumerated() where Int(p) > mean { bits |= (1 << UInt64(i)) }
        return bits
    }

    static func distance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }

    /// True when `new` is within `threshold` bits of any recent hash.
    static func isDuplicate(_ new: UInt64, recent: [UInt64], threshold: Int = 4) -> Bool {
        recent.contains { distance($0, new) <= threshold }
    }
}

/// Encrypted snapshot files plus an index table. Images are PNG data sealed
/// with AES-256-GCM under the app's Keychain key (same key as the audio vault).
struct SnapshotRecord: Identifiable, Equatable {
    let id: Int64
    let meetingId: Int64
    let t: TimeInterval
    let path: String
}

enum CaptureSnapshotStore {
    /// Key lookup, injectable for tests.
    static var keyProvider: () -> [UInt8]? = { DatabaseKey.loadOrCreate() }

    static func seal(_ data: Data, key: [UInt8]) -> Data? {
        guard let box = try? AES.GCM.seal(data, using: SymmetricKey(data: key)) else { return nil }
        return box.combined
    }

    static func open(_ sealed: Data, key: [UInt8]) -> Data? {
        guard let box = try? AES.GCM.SealedBox(combined: sealed) else { return nil }
        return try? AES.GCM.open(box, using: SymmetricKey(data: key))
    }

    static func directory(meetingId: Int64) -> URL {
        let dir = Database.storageDirectory()
            .appendingPathComponent("snapshots", isDirectory: true)
            .appendingPathComponent("meeting-\(meetingId)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Seal PNG data to `file`. Never writes plaintext; returns false when the
    /// key is missing or the write fails.
    @discardableResult
    static func writeEncrypted(_ png: Data, to file: URL, key: [UInt8]) -> Bool {
        guard let sealed = seal(png, key: key) else { return false }
        do { try sealed.write(to: file, options: .atomic); return true } catch { return false }
    }

    static func readDecrypted(from file: URL, key: [UInt8]) -> Data? {
        guard let sealed = try? Data(contentsOf: file) else { return nil }
        return open(sealed, key: key)
    }

    /// File name encodes the offset in milliseconds: snap-<ms>.png.enc
    static func fileName(t: TimeInterval) -> String { "snap-\(Int(max(0, t) * 1000)).png.enc" }

    static func offset(fromFileName name: String) -> TimeInterval? {
        guard name.hasPrefix("snap-"), name.hasSuffix(".png.enc") else { return nil }
        let mid = name.dropFirst(5).dropLast(8)
        guard let ms = Int(mid) else { return nil }
        return TimeInterval(ms) / 1000
    }

    /// Save one snapshot for a meeting (encrypted).
    static func save(png: Data, meetingId: Int64, t: TimeInterval) -> Bool {
        guard let key = keyProvider() else { return false }
        let file = directory(meetingId: meetingId).appendingPathComponent(fileName(t: t))
        return writeEncrypted(png, to: file, key: key)
    }

    static func list(in dir: URL) -> [SnapshotRecord] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var out: [SnapshotRecord] = []
        for (i, n) in names.enumerated() {
            guard let t = offset(fromFileName: n) else { continue }
            out.append(SnapshotRecord(id: Int64(i), meetingId: 0, t: t, path: dir.appendingPathComponent(n).path))
        }
        return out.sorted { $0.t < $1.t }
    }

    static func list(meetingId: Int64) -> [SnapshotRecord] {
        list(in: directory(meetingId: meetingId)).map {
            SnapshotRecord(id: $0.id, meetingId: meetingId, t: $0.t, path: $0.path)
        }
    }

    static func deleteAll(meetingId: Int64) {
        try? FileManager.default.removeItem(at: directory(meetingId: meetingId))
    }
}
