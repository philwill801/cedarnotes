import Foundation
import Speech
import AVFoundation
import CoreMedia

/// Shared shape of one live transcription channel ("You" or "Others").
/// Two engines implement it: ChannelTranscriber (SFSpeechRecognizer; on-device
/// models need the Dictation system setting) and AnalyzerChannelTranscriber
/// (SpeechAnalyzer, macOS 26+; manages its own on-device model assets and does
/// NOT need Dictation). Both are strictly on-device: no server fallback exists
/// (Phil's decision, 2026-11-30).
protocol LiveChannelTranscribing: AnyObject {
    /// Finalized utterances: (text, seconds since meeting start)
    var onFinal: (String, TimeInterval) -> Void { get set }
    /// Latest partial utterance for the live view.
    var onPartial: (String) -> Void { get set }
    /// Diagnostic hook: non-fatal engine errors.
    var onError: (String) -> Void { get set }
    /// Terminal failure the user must act on.
    var onFatalError: (String) -> Void { get set }
    /// Progress worth showing in the window (e.g. first-run model download).
    var onStatus: (String) -> Void { get set }
    func start(meetingStart: Date)
    func append(_ buffer: AVAudioPCMBuffer)
    /// Signal end of audio; final results arrive asynchronously.
    func endAudio()
    /// Flush and finish. Call endAudio() first so final results land.
    func stop()
}

#if compiler(>=6.2)

/// AVAudioConverter wrapper that normalizes any capture buffer to the format
/// SpeechAnalyzer asked for. Conversion is serialized by the lock; the capture
/// tap thread is the usual caller.
@available(macOS 26.0, *)
final class AnalyzerBufferConverter: @unchecked Sendable {
    enum Failure: LocalizedError {
        case converterCreationFailed
        case outputBufferAllocationFailed
        case conversionFailed(String)

        var errorDescription: String? {
            switch self {
            case .converterCreationFailed:
                return "AVAudioConverter could not convert between the input and analyzer formats."
            case .outputBufferAllocationFailed:
                return "The converted audio buffer could not be allocated."
            case .conversionFailed(let message):
                return "Audio conversion failed: \(message)"
            }
        }
    }

    private let lock = NSLock()
    private let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?

    init(outputFormat: AVAudioFormat) {
        self.outputFormat = outputFormat
    }

    func convert(_ inputBuffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        lock.lock()
        defer { lock.unlock() }

        if converter == nil
            || converter?.inputFormat.isEqual(inputBuffer.format) == false
            || converter?.outputFormat.isEqual(outputFormat) == false {
            converter = AVAudioConverter(from: inputBuffer.format, to: outputFormat)
            converter?.primeMethod = .none
        }
        guard let converter else { throw Failure.converterCreationFailed }

        let ratio = outputFormat.sampleRate / inputBuffer.format.sampleRate
        let capacity = max(1, AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)))
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw Failure.outputBufferAllocationFailed
        }

        final class Input: @unchecked Sendable {
            let buffer: AVAudioPCMBuffer
            var supplied = false
            init(buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        }
        let source = Input(buffer: inputBuffer)
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, inputStatus in
            guard !source.supplied else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            source.supplied = true
            inputStatus.pointee = .haveData
            return source.buffer
        }
        if status == .error || conversionError != nil {
            throw Failure.conversionFailed(conversionError?.localizedDescription ?? "Unknown converter error")
        }
        return outputBuffer
    }
}

/// Live transcription channel backed by SpeechAnalyzer / SpeechTranscriber
/// (macOS 26+). Apple's new on-device speech-to-text model, built for long-form
/// meeting audio and low-latency live results. Its assets are downloaded once
/// by the system via AssetInventory (free, no account), and it does NOT require
/// the Dictation system setting - WWDC25 session 277: "you will NOT need to tell
/// your users to go into Settings and turn on Siri or keyboard dictation for any
/// particular language." Transcription is entirely on-device; there is no
/// server path to fall back to.
@available(macOS 26.0, *)
final class AnalyzerChannelTranscriber: LiveChannelTranscribing {
    typealias Channel = ChannelTranscriber.Channel

    enum EngineError: LocalizedError {
        case unsupportedLocale
        case noCompatibleFormat

        var errorDescription: String? {
            switch self {
            case .unsupportedLocale:
                return "no on-device speech model for English is offered on this Mac"
            case .noCompatibleFormat:
                return "no audio format compatible with the speech model"
            }
        }
    }

    let channel: Channel
    var onFinal: (String, TimeInterval) -> Void = { _, _ in }
    var onPartial: (String) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    var onFatalError: (String) -> Void = { _ in }
    var onStatus: (String) -> Void = { _ in }

    /// Whether the SpeechAnalyzer engine can run here at all (macOS 26+ on
    /// supported hardware). When false the caller falls back to
    /// ChannelTranscriber (classic on-device recognition, needs Dictation).
    static var isEngineAvailable: Bool { SpeechTranscriber.isAvailable }

    private var meetingStart = Date()
    private var stopped = false
    private var ready = false
    private var transcriber: SpeechTranscriber?
    private var analyzer: SpeechAnalyzer?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AnalyzerBufferConverter?
    private var resultTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var reservedLocale: Locale?
    private var ownsReservation = false
    private let lock = NSLock()
    /// Buffers captured while the engine prepares (first run downloads the
    /// model). Newest ~500 chunks kept; audio is also on disk via the wav.
    private var pending: [AVAudioPCMBuffer] = []

    init(channel: Channel) {
        self.channel = channel
    }

    func start(meetingStart: Date) {
        self.meetingStart = meetingStart
        stopped = false
        startTask = Task { [weak self] in
            await self?.startAsync()
        }
    }

    private func startAsync() async {
        do {
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
                throw EngineError.unsupportedLocale
            }
            try Task.checkCancellation()
            let created = try await AssetInventory.reserve(locale: locale)
            ownsReservation = created
            reservedLocale = locale

            let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                onStatus("Downloading the on-device speech model (first run only)…")
                NSLog("CedarNotes: downloading SpeechTranscriber assets for %@", channel.rawValue)
                try await request.downloadAndInstall()
            }
            try Task.checkCancellation()
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                throw EngineError.noCompatibleFormat
            }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let (inputSequence, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
            try await analyzer.start(inputSequence: inputSequence)

            lock.lock()
            self.transcriber = transcriber
            self.analyzer = analyzer
            self.continuation = continuation
            self.converter = AnalyzerBufferConverter(outputFormat: format)
            let queued = pending
            pending.removeAll()
            ready = true
            lock.unlock()
            for buffer in queued { feed(buffer) }
            NSLog("CedarNotes: SpeechAnalyzer channel ready (%@, %.0fHz)", channel.rawValue, format.sampleRate)

            resultTask = Task { [weak self, transcriber] in
                do {
                    for try await result in transcriber.results {
                        guard let self, !self.stopped else { return }
                        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { continue }
                        if result.isFinal {
                            let seconds = CMTimeGetSeconds(result.range.start)
                            self.onFinal(text, seconds.isFinite && seconds >= 0 ? seconds : Date().timeIntervalSince(self.meetingStart))
                        } else {
                            self.onPartial(text)
                        }
                    }
                } catch is CancellationError {
                    // stop() cancelled the stream.
                } catch {
                    guard let self, !self.stopped else { return }
                    self.onError("speech analyzer stream ended: \(error.localizedDescription)")
                }
            }
        } catch is CancellationError {
            // Recording stopped while the engine was preparing.
        } catch {
            guard !stopped else { return }
            NSLog("CedarNotes: SpeechAnalyzer failed to start (%@): %@", channel.rawValue, error.localizedDescription)
            onFatalError("Live transcription could not start (\(error.localizedDescription)). Audio is still being saved; transcribe it after the call from the meeting view.")
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard !stopped else { return }
        lock.lock()
        if ready {
            lock.unlock()
            feed(buffer)
        } else {
            pending.append(buffer)
            if pending.count > 500 { pending.removeFirst(pending.count - 500) }
            lock.unlock()
        }
    }

    private func feed(_ buffer: AVAudioPCMBuffer) {
        guard let converter, let continuation else { return }
        do {
            let out = try converter.convert(buffer)
            guard out.frameLength > 0 else { return }
            continuation.yield(AnalyzerInput(buffer: out))
        } catch {
            onError("audio conversion: \(error.localizedDescription)")
        }
    }

    func endAudio() {
        lock.lock()
        let cont = continuation
        let analyzer = self.analyzer
        lock.unlock()
        cont?.finish()
        if let analyzer {
            Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
        }
    }

    func stop() {
        stopped = true
        startTask?.cancel()
        startTask = nil
        resultTask?.cancel()
        resultTask = nil
        lock.lock()
        let analyzer = self.analyzer
        self.analyzer = nil
        self.transcriber = nil
        self.continuation = nil
        self.converter = nil
        pending.removeAll()
        ready = false
        lock.unlock()
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        if ownsReservation, let locale = reservedLocale {
            ownsReservation = false
            Task { await AssetInventory.release(reservedLocale: locale) }
        }
    }
}

#else
// Pre-Xcode-26 toolchains (the macOS 15 CI runners) do not have the
// SpeechAnalyzer SDK types at all: compile a stub that simply reports the
// engine unavailable so every caller falls back to the classic recognizer.
// Shipping builds come from build.yml on a macos-26 runner (Xcode 26), which
// compiles the real engine above; runtime use is additionally gated by
// @available(macOS 26) and isEngineAvailable.
final class AnalyzerChannelTranscriber: LiveChannelTranscribing {
    typealias Channel = ChannelTranscriber.Channel
    let channel: Channel
    var onFinal: (String, TimeInterval) -> Void = { _, _ in }
    var onPartial: (String) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    var onFatalError: (String) -> Void = { _ in }
    var onStatus: (String) -> Void = { _ in }
    static var isEngineAvailable: Bool { false }
    init(channel: Channel) { self.channel = channel }
    func start(meetingStart: Date) {}
    func append(_ buffer: AVAudioPCMBuffer) {}
    func endAudio() {}
    func stop() {}
}
#endif
