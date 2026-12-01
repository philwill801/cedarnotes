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
    private var audioFile: AVAudioFile?
    private var fileFormat: AVAudioFormat?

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

    func start(audioFileURL: URL) async throws {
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

        // Also record the system channel to disk for post-meeting speaker splitting.
        // Format: 16 kHz mono 16-bit PCM WAV — exactly what the diarization model reads.
        let wavSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        if let fmt = AVAudioFormat(settings: wavSettings) {
            fileFormat = fmt
            audioFile = try? AVAudioFile(forWriting: audioFileURL, settings: wavSettings)
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        // .screen output is intentionally not added: audio only.
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        NSLog("CedarNotes: system-audio stop begin (%d buffers)", buffersReceived)
        if let stream {
            try? await stream.stopCapture()
        }
        stream = nil
        audioFile = nil
        NSLog("CedarNotes: system-audio stop end")
    }

    private func handle(_ sampleBuffer: CMSampleBuffer) {
        buffersReceived += 1
        let trace = buffersReceived <= 3 || buffersReceived % 100 == 0
        if trace {
            NSLog("CedarNotes: system-audio buffer #%d (%d samples)", buffersReceived, CMSampleBufferGetNumSamples(sampleBuffer))
        }
        // Write original to disk (best effort) for later diarization.
        if trace { NSLog("CedarNotes: buffer #%d convert-for-file begin", buffersReceived) }
        let raw = audioFile.flatMap { _ in fileFormat.flatMap { converter.convert(sampleBuffer, to: $0) } }
        if trace { NSLog("CedarNotes: buffer #%d convert-for-file end (%@)", buffersReceived, raw == nil ? "nil" : "ok") }
        if let audioFile, let raw {
            if trace { NSLog("CedarNotes: buffer #%d wav write begin", buffersReceived) }
            try? audioFile.write(from: raw)
            if trace { NSLog("CedarNotes: buffer #%d wav write end", buffersReceived) }
        }
        if trace { NSLog("CedarNotes: buffer #%d convert-for-speech begin", buffersReceived) }
        if let converted = converter.convert(sampleBuffer) {
            if trace { NSLog("CedarNotes: buffer #%d convert-for-speech end", buffersReceived) }
            onBuffer(converted)
        } else if trace {
            NSLog("CedarNotes: buffer #%d convert-for-speech nil", buffersReceived)
        }
    }
}

extension SystemAudioCapture: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        handle(sampleBuffer)
    }
}

