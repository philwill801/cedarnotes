import Foundation
import AVFoundation
import CoreMedia

/// Converts arbitrary audio (CMSampleBuffer from ScreenCaptureKit, or taps from AVAudioEngine)
/// into 16 kHz mono Float32 AVAudioPCMBuffers for the Speech framework.
final class PCMConverter {
    let targetFormat: AVAudioFormat
    private var converters: [String: AVAudioConverter] = [:]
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
        let converter: AVAudioConverter
        if let existing = converters[key] {
            converter = existing
        } else {
            guard let created = AVAudioConverter(from: inputFormat, to: format) else { return nil }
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
        if error != nil { return nil }
        return outputBuffer
    }
}
