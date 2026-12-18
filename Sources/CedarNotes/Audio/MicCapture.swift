import Foundation
import AVFoundation

/// Captures the user's microphone ("You") via AVAudioEngine.
final class MicCapture {
    private let engine = AVAudioEngine()
    private let converter: PCMConverter
    private var running = false

    var onBuffer: (AVAudioPCMBuffer) -> Void = { _ in }

    init(converter: PCMConverter) {
        self.converter = converter
    }

    static func requestPermission() async -> Bool {
        await withCheckedContinuation { cont in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                cont.resume(returning: granted)
            }
        }
    }

    func start() throws {
        guard !running else { return }
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "CedarNotes", code: 2, userInfo: [NSLocalizedDescriptionKey: "No microphone available"])
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            if let converted = self.converter.convert(buffer: buffer) {
                self.onBuffer(converted)
            }
        }
        engine.prepare()
        do {
            try engine.start()
            running = true
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            throw error
        }
    }

    func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
    }
}
