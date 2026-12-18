import Foundation
import ScreenCaptureKit
import AVFoundation
import CoreMedia

/// Captures system audio (everything the Mac plays, i.e. the other people on the call)
/// via ScreenCaptureKit. No bot, works with any call app.
final class SystemAudioCapture: NSObject {
    private var stream: SCStream?
    private let converter: PCMConverter
    private let queue = DispatchQueue(label: "cedarnotes.systemaudio", qos: .userInitiated)
    private var writer: EncryptedPhoneChunks?
    private(set) var written: EncryptedPhoneChunks.Result?
    private var accepting = false
    private var ignore = false

    var diskWriteFailed: Bool { queue.sync { writer?.didFail == true } }
    var alignmentReliable: Bool { queue.sync { !ignore } }

    /// Called on an internal queue with 16 kHz mono buffers.
    var onBuffer: (AVAudioPCMBuffer) -> Void = { _ in }

    /// Diagnostics: how many audio buffers actually arrived.
    private(set) var buffersReceived = 0

    init(converter: PCMConverter) {
        self.converter = converter
        super.init()
    }

    static func requestPermission() async -> Bool {
        // ScreenCaptureKit surfaces the system "Screen & System Audio Recording" prompt
        // the first time shareable content is requested.
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            return true
        } catch {
            NSLog("CedarNotes: shareable content error: \(error.localizedDescription)")
            return false
        }
    }

    func start(writer: EncryptedPhoneChunks) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw NSError(domain: "CedarNotes", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display found for audio capture"])
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        // Keep the (required) video surface tiny and slow; we only want audio.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 8

        queue.sync { self.writer = writer; accepting = true }
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        // .screen output is intentionally not added: audio only.
        self.stream = stream
        try await stream.startCapture()
    }

    func stop() async {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        queue.sync {
            accepting = false
            if let writer { written = writer.finish(); self.writer = nil }
        }
    }

    private func handle(_ sampleBuffer: CMSampleBuffer) {
        buffersReceived += 1
        let paused = CapturePauseGate.shared.isPaused
        if let buffer = converter.convert(sampleBuffer) {
            if accepting {
                if paused { ignore = true }
                else if let data = buffer.floatChannelData?[0] {
                    writer?.append(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
                }
            }
            onBuffer(buffer)
        } else if accepting { ignore = true }
    }

}

extension SystemAudioCapture: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        handle(sampleBuffer)
    }
}

