import AVFoundation
import CryptoKit
import Foundation

/// Copy and normalize a user-selected audio file into encrypted phone-format
/// chunks. Source file is read-only, never moved, edited or uploaded.
enum AudioImport {
    static func copy(from url: URL, meetingID: Int64, key: [UInt8], directory: URL) async throws -> TimeInterval {
        try await Task.detached(priority: .utility) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let file = try AVAudioFile(forReading: url)
            let input = file.processingFormat
            guard file.length > 0, input.sampleRate > 0, input.channelCount > 0,
                  Double(file.length) / input.sampleRate <= 4 * 60 * 60 else { throw CocoaError(.fileReadTooLarge) }
            let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
            let key = SymmetricKey(data: key)
            let writer = try EncryptedPhoneChunks(directory: directory, meeting: meetingID) { data in
                guard let result = try AES.GCM.seal(data, using: key).combined else { throw EncryptedPhoneChunks.Failure.emptyCiphertext }
                return result
            }
            func append(_ buf: AVAudioPCMBuffer) throws {
                guard let storage = buf.floatChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
                writer.append(UnsafeBufferPointer(start: storage, count: Int(buf.frameLength)))
            }
            if input == output {
                guard let buf = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 8192) else { throw CocoaError(.fileReadCorruptFile) }
                while file.framePosition < file.length {
                    try file.read(into: buf)
                    guard buf.frameLength > 0 else { break }
                    try append(buf)
                }
            } else {
                guard let converter = AVAudioConverter(from: input, to: output),
                      let buf = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 8192) else { throw CocoaError(.fileReadCorruptFile) }
                var readError: Error?
                var done = false
                while !done {
                    var error: NSError?
                    let status = converter.convert(to: buf, error: &error) { count, state in
                        if file.framePosition >= file.length || readError != nil {
                            state.pointee = .endOfStream
                            return nil
                        }
                        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: min(65536,max(1,count))) else {
                            readError = CocoaError(.fileReadCorruptFile)
                            state.pointee = .endOfStream
                            return nil
                        }
                        do {
                            try file.read(into: inputBuffer)
                            state.pointee = inputBuffer.frameLength == 0 ? .endOfStream : .haveData
                            return inputBuffer.frameLength == 0 ? nil : inputBuffer
                        } catch {
                            readError = error
                            state.pointee = .endOfStream
                            return nil
                        }
                    }
                    if let readError { throw readError }
                    if let error { throw error }
                    if buf.frameLength > 0 { try append(buf) }
                    switch status {
                    case .haveData: guard buf.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
                    case .endOfStream: done = true
                    case .inputRanDry, .error: throw CocoaError(.fileReadCorruptFile)
                    @unknown default: throw CocoaError(.fileReadCorruptFile)
                    }
                }
            }
            let result = writer.finish()
            guard !result.failed, result.committedFrames > 0 else { throw CocoaError(.fileWriteUnknown) }
            return Double(result.committedFrames) / 16000
        }.value
    }
}
