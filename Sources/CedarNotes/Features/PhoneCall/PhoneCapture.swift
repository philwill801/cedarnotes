import AVFoundation
import CryptoKit
import Foundation

/// Dedicated microphone-only input. No screen, accessibility, or desktop-audio capture.
final class PhoneCapture: @unchecked Sendable {
    private let microphone = MicCapture(converter: PCMConverter())
    private let writer: EncryptedPhoneChunks
    private let queue = DispatchQueue(label: "CedarNotes.phone-chunk-writer")
    private let capacity = DispatchSemaphore(value: 8)
    private let lock = NSLock()
    private var active = true
    private var overflow = 0
    private var writerFailed = false

    init(meetingID: Int64, key: [UInt8], activity: RecordingActivity) throws {
        let captureKey = SymmetricKey(data: key)
        writer = try EncryptedPhoneChunks(directory: Database.audioDirectory(), meeting: meetingID) { plain in
            guard let data = try AES.GCM.seal(plain, using: captureKey).combined else { throw EncryptedPhoneChunks.Failure.emptyCiphertext }
            return data
        }
        microphone.onBuffer = { [weak self] buffer in
            guard let self, let ptr = buffer.floatChannelData?[0] else { return }
            let samples = UnsafeBufferPointer(start: ptr, count: Int(buffer.frameLength))
            self.accept(samples, activity: activity)
        }
    }

    func start() throws { try microphone.start() }

    private func accept(_ input: UnsafeBufferPointer<Float>, activity: RecordingActivity) {
        if CapturePauseGate.shared.isPaused { activity.clearPartialAudio(); return }
        lock.lock(); defer { lock.unlock() }
        guard active else { return }
        // Stop accepting after the first overflow. Continuing would silently remove time from the middle.
        guard !writerFailed, overflow == 0, capacity.wait(timeout: .now()) == .success else { overflow += input.count; return }
        activity.observe(input, channel: .mic, now: ProcessInfo.processInfo.systemUptime)
        let owned = Array(input)
        queue.async {
            defer { self.capacity.signal() }
            owned.withUnsafeBufferPointer(self.writer.append)
            if self.writer.didFail {
                self.lock.lock(); self.writerFailed = true; self.lock.unlock()
            }
        }
    }

    var reportedFailure: Bool {
        lock.lock(); defer { lock.unlock() }
        return writerFailed || overflow > 0
    }

    func stop() async -> EncryptedPhoneChunks.Result {
        let lost = deactivate()
        microphone.stop()
        return await withCheckedContinuation { cont in
            queue.async {
                let result = self.writer.finish()
                cont.resume(returning: .init(committedParts: result.committedParts, committedFrames: result.committedFrames,
                                             droppedFrames: result.droppedFrames + lost, failed: result.failed || lost > 0))
            }
        }
    }

    private func deactivate() -> Int {
        lock.lock(); defer { lock.unlock() }
        active = false
        return overflow
    }
}
