import Foundation
import CryptoKit

/// Encryption at rest for meeting audio recordings.
///
/// The capture path writes a plain WAV while the meeting runs (streaming writes
/// can't be one-shot sealed); as soon as recording stops, the WAV is sealed with
/// AES-256-GCM under the same Keychain-held key as the database and the plain
/// file is removed. Readers (speaker diarization) get a short-lived decrypted
/// temp copy that is deleted after use.
enum AudioVault {
    static func encryptedURL(for wavURL: URL) -> URL {
        URL(fileURLWithPath: wavURL.path + ".enc")
    }

    /// Key lookup, injectable for tests. Production path is the Keychain.
    static var keyProvider: () -> [UInt8]? = { DatabaseKey.loadOrCreate() }

    /// Seal the WAV and remove the plaintext. Idempotent: an already-encrypted
    /// file is left alone, a missing file is a no-op.
    ///
    /// On ANY failure (key unavailable, seal error, write error) the plaintext
    /// is KEPT and false is returned. Never delete the user's only copy of a
    /// recording; the caller surfaces a loud warning instead.
    @discardableResult
    static func encrypt(at wavURL: URL) -> Bool {
        let fm = FileManager.default
        let encURL = encryptedURL(for: wavURL)
        if !fm.fileExists(atPath: wavURL.path) { return true }
        if fm.fileExists(atPath: encURL.path) {
            try? fm.removeItem(at: wavURL)
            return true
        }
        guard let key = keyProvider() else {
            NSLog("CedarNotes: WARNING audio key unavailable; keeping \(wavURL.lastPathComponent) UNENCRYPTED - the caller must warn the user")
            return false
        }
        do {
            let plain = try Data(contentsOf: wavURL, options: .mappedIfSafe)
            let sealed = try AES.GCM.seal(plain, using: SymmetricKey(data: key))
            guard let combined = sealed.combined else { return false }
            try combined.write(to: encURL, options: .atomic)
            try fm.removeItem(at: wavURL)
            NSLog("CedarNotes: encrypted meeting audio %@", wavURL.lastPathComponent)
            return true
        } catch {
            NSLog("CedarNotes: WARNING audio encryption failed (\(error.localizedDescription)); keeping \(wavURL.lastPathComponent) UNENCRYPTED - the caller must warn the user")
            return false
        }
    }

    /// A readable WAV path for a consumer that needs a real file: the plain file
    /// when it exists (e.g. mid-recording or a fixture), otherwise a decrypted
    /// temp copy. Call `removeTemp(_:)` when done; only temp copies are removed.
    static func plaintextURL(for wavURL: URL) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: wavURL.path) { return wavURL }
        let encURL = encryptedURL(for: wavURL)
        guard fm.fileExists(atPath: encURL.path),
              let key = DatabaseKey.loadOrCreate() else { return nil }
        do {
            let combined = try Data(contentsOf: encURL)
            let box = try AES.GCM.SealedBox(combined: combined)
            let plain = try AES.GCM.open(box, using: SymmetricKey(data: key))
            let tmp = URL(fileURLWithPath: NSTemporaryDirectory() + "cedarnotes-audio-\(UUID().uuidString).wav")
            try plain.write(to: tmp)
            return tmp
        } catch {
            NSLog("CedarNotes: audio decryption failed: \(error.localizedDescription)")
            return nil
        }
    }

    static func phoneWAV(for wavURL: URL) throws -> Data {
        guard let key = keyProvider() else { throw CocoaError(.fileReadNoPermission) }
        let combined = try Data(contentsOf: encryptedURL(for: wavURL))
        return try AES.GCM.open(AES.GCM.SealedBox(combined: combined), using: SymmetricKey(data: key))
    }

    /// Never read a plaintext sibling in the library. The temporary pathname
    /// is private to the local process account and removed after the consumer.
    static func withPhonePlaintext<T>(for wavURL: URL, body: (URL) async throws -> T) async throws -> T {
        try await withPhoneWAV(try phoneWAV(for: wavURL), body: body)
    }

    static func withPhoneWAV<T>(_ plain: Data, body: (URL) async throws -> T) async throws -> T {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("cedarnotes-phone-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let tmp = scratch.appendingPathComponent("audio.wav")
        try plain.write(to: tmp, options: .withoutOverwriting)
        return try await body(tmp)
    }

    /// Remove a temp copy produced by plaintextURL. Never removes originals.
    static func removeTemp(_ url: URL) {
        guard url.path.hasPrefix(NSTemporaryDirectory()) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Delete both the plain and encrypted forms of a meeting's audio.
    static func deleteAudio(for wavURL: URL) {
        try? FileManager.default.removeItem(at: wavURL)
        try? FileManager.default.removeItem(at: encryptedURL(for: wavURL))
    }
}
