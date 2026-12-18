import Foundation

/// Since this writer never tees microphone PCM to a plain file, interruption can
/// lose only the pending chunk. Finished parts are complete encrypted WAVs.
final class EncryptedPhoneChunks: @unchecked Sendable {
    enum Failure: Error { case emptyCiphertext, destinationExists, invalidChunkSize }
    struct Result { let committedParts: Int; let committedFrames: Int; let droppedFrames: Int; let failed: Bool }
    private static let hz = 16_000
    private let lock = NSLock()
    private let directory: URL
    private let stem: String
    private let limit: Int
    private let seal: (Data) throws -> Data
    private var pcm = Data()
    private var parts = 0
    private var frames = 0
    private var dropped = 0
    private var failed = false
    private var closed = false

    init(directory: URL, meeting: Int64, chunkFrames: Int = 16_000 * 30, stem: String? = nil, seal: @escaping (Data) throws -> Data) throws {
        guard chunkFrames > 0, chunkFrames <= 16_000 * 60 else { throw Failure.invalidChunkSize }
        self.directory = directory
        let base = "meeting-\(meeting)"
        let stem = stem ?? base
        guard stem == base || (stem.hasPrefix(base + "-part") && stem.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })) else { throw Failure.destinationExists }
        self.stem = stem
        self.limit = chunkFrames
        self.seal = seal
        pcm.reserveCapacity(chunkFrames * 2)
    }

    /// Capture calls this on its serial writer queue, not the audio callback or the UI thread.
    func append(_ input: UnsafeBufferPointer<Float>) {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        for i in input.indices {
            if failed { dropped += input.count - i; return }
            let sample = input[i]
            let x = sample.isFinite ? min(1, max(-1, sample)) : 0
            var value = Int16((x * 32767).rounded()).littleEndian
            withUnsafeBytes(of: &value) { pcm.append(contentsOf: $0) }
            if pcm.count == limit * 2 { sealPending() }
        }
    }

    var didFail: Bool { lock.lock(); defer { lock.unlock() }; return failed }

    func finish() -> Result {
        lock.lock(); defer { lock.unlock() }
        if !closed {
            if !failed { sealPending() }
            closed = true
        }
        return Result(committedParts: parts, committedFrames: frames, droppedFrames: dropped, failed: failed)
    }

    private func sealPending() {
        guard !pcm.isEmpty else { return }
        let n = pcm.count / 2
        let name = Self.partName(stem: stem, index: parts)
        let dest = directory.appendingPathComponent(name + ".enc")
        do {
            let ciphertext = try seal(Self.wav(pcm))
            guard !ciphertext.isEmpty else { throw Failure.emptyCiphertext }
            // No replace: a stale callback or collision cannot destroy a completed part.
            guard !FileManager.default.fileExists(atPath: dest.path) else { throw Failure.destinationExists }
            try Self.commit(ciphertext, to: dest)
            parts += 1
            frames += n
        } catch {
            failed = true
            dropped += n
        }
        pcm.removeAll(keepingCapacity: !failed)
    }

    private static func partName(stem: String, index: Int) -> String {
        if index == 0 { return stem + ".wav" }
        return stem + "-partphone-" + String(format: "%08d", index) + ".wav"
    }

    private static func commit(_ ciphertext: Data, to dest: URL) throws {
        let fm = FileManager.default
        let tmp = dest.deletingLastPathComponent().appendingPathComponent(".phone-sealing-\(UUID().uuidString)")
        guard fm.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? fm.removeItem(at: tmp) }
        let file = try FileHandle(forWritingTo: tmp)
        do {
            try file.write(contentsOf: ciphertext)
            try file.synchronize()
            try file.close()
        } catch {
            try? file.close()
            throw error
        }
        // A same-directory hard link publishes a complete ciphertext without replacing a prior part.
        try fm.linkItem(at: tmp, to: dest)
    }

    /// Join authenticated, ordered parts in the writer's fixed sample format.
    /// The cap limits scratch size and on-device model work. Never truncate.
    static func joinedWAV(partCount: Int, maxFrames: Int = 16_000 * 30 * 60, part: (Int) throws -> Data) throws -> Data {
        guard maxFrames > 0, maxFrames <= 16_000 * 30 * 60, partCount > 0 else { throw CocoaError(.fileReadTooLarge) }
        var pcm = Data()
        for i in 0..<partCount {
            let p = try part(i)
            let count = try frameCount(p)
            guard count * 2 <= maxFrames * 2 - pcm.count else { throw CocoaError(.fileReadTooLarge) }
            pcm.append(p.dropFirst(44))
        }
        return wav(pcm)
    }

    static func frameCount(_ p: Data) throws -> Int {
        let expected = wav(Data())
        guard p.count > 44, p.count.isMultiple(of: 2), p.prefix(4) == expected.prefix(4),
              p[8..<40] == expected[8..<40] else { throw CocoaError(.fileReadCorruptFile) }
        let size = (0..<4).reduce(UInt32(0)) { $0 | UInt32(p[40+$1]) << ($1 * 8) }
        let riff = (0..<4).reduce(UInt32(0)) { $0 | UInt32(p[4+$1]) << ($1 * 8) }
        guard Int(size) == p.count - 44, Int(riff) == p.count - 8 else { throw CocoaError(.fileReadCorruptFile) }
        return Int(size) / 2
    }

    static func wav(_ pcm: Data) -> Data {
        var out = Data()
        func tag(_ s: String) { out.append(contentsOf: s.utf8) }
        func u16(_ x: UInt16) { var n = x.littleEndian; withUnsafeBytes(of: &n) { out.append(contentsOf: $0) } }
        func u32(_ x: UInt32) { var n = x.littleEndian; withUnsafeBytes(of: &n) { out.append(contentsOf: $0) } }
        tag("RIFF"); u32(UInt32(36 + pcm.count)); tag("WAVE"); tag("fmt "); u32(16)
        u16(1); u16(1); u32(UInt32(hz)); u32(UInt32(hz * 2)); u16(2); u16(16)
        tag("data"); u32(UInt32(pcm.count)); out.append(pcm)
        return out
    }
}
