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
    // The diarization WAV is written by hand (plain 16 kHz mono Int16 RIFF).
    // AVAudioFile.write traps hard on edge cases (e.g. zero-frame buffers from a
    // priming converter); a direct append cannot.
    private var wavHandle: FileHandle?
    private var wavDataBytes: UInt32 = 0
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
            FileManager.default.createFile(atPath: audioFileURL.path, contents: nil)
            if let handle = try? FileHandle(forWritingTo: audioFileURL) {
                wavHandle = handle
                wavDataBytes = 0
                writeWAVHeader(handle, dataBytes: 0)
            }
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
        if let handle = wavHandle {
            writeWAVHeader(handle, dataBytes: wavDataBytes)
            try? handle.close()
        }
        wavHandle = nil
        NSLog("CedarNotes: system-audio stop end (%d wav bytes)", wavDataBytes)
    }

    /// Standard 44-byte RIFF/WAVE header for 16 kHz mono Int16 PCM.
    private func writeWAVHeader(_ handle: FileHandle, dataBytes: UInt32) {
        var header = Data()
        func tag(_ s: String) { header.append(contentsOf: s.utf8) }
        func u32(_ v: UInt32) { var le = v.littleEndian; header.append(Data(bytes: &le, count: 4)) }
        func u16(_ v: UInt16) { var le = v.littleEndian; header.append(Data(bytes: &le, count: 2)) }
        tag("RIFF"); u32(36 + dataBytes); tag("WAVE")
        tag("fmt "); u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        tag("data"); u32(dataBytes)
        handle.seek(toFileOffset: 0)
        handle.write(header)
    }

    private func handle(_ sampleBuffer: CMSampleBuffer) {
        buffersReceived += 1
        let trace = buffersReceived <= 3 || buffersReceived % 100 == 0
        if trace {
            NSLog("CedarNotes: system-audio buffer #%d (%d samples)", buffersReceived, CMSampleBufferGetNumSamples(sampleBuffer))
        }
        // Write original to disk (best effort) for later diarization.
        if trace { NSLog("CedarNotes: buffer #%d convert-for-file begin", buffersReceived) }
        let raw = wavHandle.flatMap { _ in fileFormat.flatMap { converter.convert(sampleBuffer, to: $0) } }
        if trace { NSLog("CedarNotes: buffer #%d convert-for-file end (%@)", buffersReceived, raw == nil ? "nil" : "ok") }
        if let handle = wavHandle, let raw, raw.frameLength > 0,
           raw.format.commonFormat == .pcmFormatInt16, raw.format.channelCount == 1,
           let channels = raw.int16ChannelData {
            if trace { NSLog("CedarNotes: buffer #%d wav write begin (%d frames)", buffersReceived, raw.frameLength) }
            let bytes = Int(raw.frameLength) * MemoryLayout<Int16>.size
            handle.write(Data(bytes: channels[0], count: bytes))
            wavDataBytes += UInt32(bytes)
            if trace { NSLog("CedarNotes: buffer #%d wav write end", buffersReceived) }
        } else if trace {
            NSLog("CedarNotes: buffer #%d wav write skipped (empty or unexpected format %@)", buffersReceived, raw.map { "\($0.format)" } ?? "nil")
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

