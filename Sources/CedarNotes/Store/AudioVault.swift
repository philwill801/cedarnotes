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

    /// Seal the WAV and remove the plaintext. Idempotent: an already-encrypted
    /// file is left alone, a missing file is a no-op.
    @discardableResult
    static func encrypt(at wavURL: URL) -> Bool {
        let fm = FileManager.default
        let encURL = encryptedURL(for: wavURL)
        if !fm.fileExists(atPath: wavURL.path) { return true }
        if fm.fileExists(atPath: encURL.path) {
            try? fm.removeItem(at: wavURL)
            return true
        }
        guard let key = DatabaseKey.loadOrCreate() else {
            NSLog("CedarNotes: audio key unavailable; leaving \(wavURL.lastPathComponent) unencrypted is NOT acceptable, removing it")
            // No plaintext fallback: better to drop the recording than store it open.
            try? fm.removeItem(at: wavURL)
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
            NSLog("CedarNotes: audio encryption failed: \(error.localizedDescription)")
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
