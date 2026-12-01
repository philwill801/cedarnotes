import Foundation
import AVFoundation
import CoreMedia

/// Converts arbitrary audio (CMSampleBuffer from ScreenCaptureKit, or taps from AVAudioEngine)
/// into 16 kHz mono Float32 AVAudioPCMBuffers for the Speech framework.
final class PCMConverter {
    let targetFormat: AVAudioFormat
    private var converters: [String: AVAudioConverter] = [:]
    private var loggedKeys = Set<String>()
    private let lock = NSLock()

    init() {
        targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    }

    /// Copy a CMSampleBuffer's PCM data into a fresh AVAudioPCMBuffer of the same format.
    func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numSamples > 0,
              let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc),
              let inputFormat = AVAudioFormat(streamDescription: asbd) else { return nil }
        let frameCount = AVAudioFrameCount(numSamples)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount) else { return nil }
        buffer.frameLength = frameCount
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: buffer.mutableAudioBufferList
        )
        guard status == noErr else { return nil }
        return buffer
    }

    /// Convert a CMSampleBuffer to the 16 kHz mono target format.
    func convert(_ sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let input = pcmBuffer(from: sampleBuffer) else { return nil }
        return convert(buffer: input)
    }

    /// Convert a CMSampleBuffer into a specific format (used for the raw 48 kHz recording).
    func convert(_ sampleBuffer: CMSampleBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let input = pcmBuffer(from: sampleBuffer) else { return nil }
        return convert(buffer: input, to: format)
    }

    /// Convert an AVAudioPCMBuffer (e.g. from an AVAudioEngine tap) to the target format.
    func convert(buffer inputBuffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        convert(buffer: inputBuffer, to: targetFormat)
    }

    private func convert(buffer inputBuffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        lock.lock()
        defer { lock.unlock() }

        let inputFormat = inputBuffer.format
        if inputFormat.sampleRate == format.sampleRate
            && inputFormat.channelCount == format.channelCount
            && inputFormat.commonFormat == format.commonFormat
            && inputFormat.isInterleaved == format.isInterleaved {
            return inputBuffer
        }

        let key = "\(inputFormat.sampleRate)-\(inputFormat.channelCount)-\(inputFormat.commonFormat.rawValue)-\(inputFormat.isInterleaved)-to-\(format.sampleRate)-\(format.channelCount)"
        if let direct = avConvert(inputBuffer, to: format, key: key) {
            return direct
        }
        // Fallback: AVAudioConverter refuses some target formats (observed on macOS
        // runners: Float32 speech format fails while Int16 succeeds on every buffer).
        // Route through 16 kHz mono Int16, then map Int16 -> Float32 by hand.
        if format.commonFormat == .pcmFormatFloat32, format.channelCount == 1 {
            let bridgeFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: format.sampleRate, channels: 1, interleaved: true)!
            let bridgeKey = "\(inputFormat.sampleRate)-\(inputFormat.channelCount)-\(inputFormat.commonFormat.rawValue)-\(inputFormat.isInterleaved)-bridge-to-\(format.sampleRate)"
            if let s16 = avConvert(inputBuffer, to: bridgeFormat, key: bridgeKey),
               s16.frameLength > 0,
               let src = s16.int16ChannelData,
               let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: s16.frameLength) {
                out.frameLength = s16.frameLength
                let dst = out.floatChannelData![0]
                let n = Int(s16.frameLength)
                for i in 0..<n { dst[i] = Float32(src[0][i]) / 32768.0 }
                if loggedKeys.insert(key + "-bridge").inserted {
                    NSLog("CedarNotes: PCMConverter used Int16 bridge for %@", key)
                }
                return out
            }
        }
        if loggedKeys.insert(key + "-fail").inserted {
            NSLog("CedarNotes: PCMConverter could not convert %@ -> %@", "\(inputFormat)", "\(format)")
        }
        return nil
    }

    private func avConvert(_ inputBuffer: AVAudioPCMBuffer, to format: AVAudioFormat, key: String) -> AVAudioPCMBuffer? {
        let inputFormat = inputBuffer.format
        if inputFormat.sampleRate == format.sampleRate
            && inputFormat.channelCount == format.channelCount
            && inputFormat.commonFormat == format.commonFormat
            && inputFormat.isInterleaved == format.isInterleaved {
            return inputBuffer
        }
        let converter: AVAudioConverter
        if let existing = converters[key] {
            converter = existing
        } else {
            guard let created = AVAudioConverter(from: inputFormat, to: format) else {
                if loggedKeys.insert(key + "-create").inserted {
                    NSLog("CedarNotes: PCMConverter converter creation failed for %@ (from %@)", key, "\(inputFormat)")
                }
                return nil
            }
            converters[key] = created
            converter = created
        }
        // A converter that saw .endOfStream stays finished; without a reset,
        // every buffer after the first converts to zero frames.
        converter.reset()

        let ratio = format.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(inputBuffer.frameLength) * ratio).rounded(.up) + 1024)
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }

        var consumed = false
        var error: NSError?
        converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return inputBuffer
        }
        if let error {
            if loggedKeys.insert(key + "-err").inserted {
                NSLog("CedarNotes: PCMConverter convert error for %@: %@", key, error.localizedDescription)
            }
            return nil
        }
        if outputBuffer.frameLength == 0 {
            if loggedKeys.insert(key + "-zero").inserted {
                NSLog("CedarNotes: PCMConverter produced zero frames for %@", key)
            }
            return nil
        }
        return outputBuffer
    }
}
