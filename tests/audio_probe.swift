import AVFoundation
import ScreenCaptureKit
import CoreMedia
import Foundation

// What can this Mac actually capture, and does the captured audio carry real
// signal? Run: swift tests/audio_probe.swift
print("== audio input devices ==")
let discovery = AVCaptureDevice.DiscoverySession(
    deviceTypes: [.microphone, .external],
    mediaType: .audio,
    position: .unspecified
)
print(discovery.devices.isEmpty ? "(none)" : discovery.devices.map { $0.localizedName }.joined(separator: ", "))
print("mic authorization raw: \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")

// Collects audio buffers and measures amplitude so "capture works" means
// usable samples, not merely a stream that started.
final class SampleSink: NSObject, SCStreamOutput {
    var buffers = 0
    var samples = 0
    var peak: Double = 0
    var sumSquares: Double = 0
    var formatDesc = "(none yet)"

    func stream(_ stream: SCStream, didOutputSampleBuffer sbuf: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, CMSampleBufferDataIsReady(sbuf) else { return }
        if let fmt = CMSampleBufferGetFormatDescription(sbuf),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee {
            formatDesc = "\(asbd.mSampleRate) Hz, \(asbd.mChannelsPerFrame) ch, fmt \(String(format: "0x%x", asbd.mFormatID))"
        }
        var blockBuffer: CMBlockBuffer?
        var abl = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 0, mData: nil)
        )
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sbuf,
            bufferListSizeNeededOut: nil,
            bufferListOut: &abl,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return }
        buffers += 1
        let n = Int(abl.mBuffers.mDataByteSize)
        guard n > 0, let data = abl.mBuffers.mData else { return }
        if let fmt = CMSampleBufferGetFormatDescription(sbuf),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee,
           (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 {
            let count = n / MemoryLayout<Float>.size
            let ptr = data.assumingMemoryBound(to: Float.self)
            for i in 0..<count {
                let v = Double(ptr[i])
                sumSquares += v * v
                peak = max(peak, abs(v))
            }
            samples += count
        } else {
            let count = n / MemoryLayout<Int16>.size
            let ptr = data.assumingMemoryBound(to: Int16.self)
            for i in 0..<count {
                let v = Double(ptr[i]) / 32768.0
                sumSquares += v * v
                peak = max(peak, abs(v))
            }
            samples += count
        }
    }

    var rms: Double { samples > 0 ? (sumSquares / Double(samples)).squareRoot() : 0 }
}

print("== screen/system-audio capture attempt ==")
let sem = DispatchSemaphore(value: 0)
Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            print("shareable content: no displays")
            sem.signal()
            return
        }
        print("shareable content ok: \(content.displays.count) display(s), \(content.windows.count) window(s)")
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        let sink = SampleSink()
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: DispatchQueue(label: "probe.audio"))
        try await stream.startCapture()
        print("SCStream audio capture STARTED (permission granted on this machine)")

        // Play known speech while capturing, so silence in the buffers means
        // the pipeline lost it, not that nothing was playing.
        let speaker = Process()
        speaker.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        speaker.arguments = ["-v", "Samantha", "Testing one two three. The quick brown fox jumps over the lazy dog."]
        try speaker.run()
        speaker.waitUntilExit()
        try await Task.sleep(nanoseconds: 1_000_000_000)
        try await stream.stopCapture()

        print("captured format: \(sink.formatDesc)")
        print("captured buffers: \(sink.buffers), samples: \(sink.samples), peak: \(String(format: "%.4f", sink.peak)), rms: \(String(format: "%.4f", sink.rms))")
        if sink.samples > 0 && sink.peak > 0.01 {
            print("PASS: captured audio contains real signal (peak above silence threshold)")
        } else if sink.samples > 0 {
            print("FAIL: capture delivered samples but they are SILENCE (peak \(String(format: "%.4f", sink.peak)))")
        } else {
            print("FAIL: capture delivered no audio samples")
        }
    } catch {
        print("capture error: \(error.localizedDescription)")
    }
    sem.signal()
}
if sem.wait(timeout: .now() + 40) == .timedOut {
    print("SCStream attempt timed out after 40s")
}
