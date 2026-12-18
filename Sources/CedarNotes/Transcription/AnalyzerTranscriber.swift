import Foundation
import Speech
import AVFoundation
import CoreMedia

/// Shared shape of one live transcription channel ("You" or "Others").
/// Two engines implement it: ChannelTranscriber (SFSpeechRecognizer; on-device
/// models need the Dictation system setting) and AnalyzerChannelTranscriber
/// (SpeechAnalyzer, macOS 26+; manages its own on-device model assets and does
/// NOT need Dictation). Both are strictly on-device: no server fallback exists
/// (Alex's decision, 2026-11-30).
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

enum AnalyzerEngineError: LocalizedError {
    /// Neither SpeechTranscriber nor DictationTranscriber offers an English
    /// model on this Mac. Callers may fall back to another engine.
    case noSupportedModule
    case noCompatibleFormat

    var errorDescription: String? {
        switch self {
        case .noSupportedModule:
            return "no on-device speech model for English is offered on this Mac"
        case .noCompatibleFormat:
            return "no audio format compatible with the speech model"
        }
    }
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

/// One speech-to-text module for SpeechAnalyzer: Apple's new model
/// (SpeechTranscriber) where the hardware supports it - isAvailable is
/// hardware-sensitive and is false on some Macs and VMs - otherwise the
/// dictation-model module (DictationTranscriber), which uses the same model as
/// system dictation but, unlike the old SFSpeechRecognizer path, does NOT need
/// the Dictation system setting (WWDC25 session 277: "you will NOT need to tell
/// your users to go into Settings and turn on Siri or keyboard dictation for
/// any particular language"). Both run entirely on-device; assets download once
/// via AssetInventory (free, system-managed, no account).
@available(macOS 26.0, *)
enum AnalyzerModule {
    case transcriber(SpeechTranscriber, Locale)
    case dictation(DictationTranscriber, Locale)

    var speechModule: any SpeechModule {
        switch self {
        case .transcriber(let t, _): return t
        case .dictation(let d, _): return d
        }
    }
    var locale: Locale {
        switch self {
        case .transcriber(_, let l): return l
        case .dictation(_, let l): return l
        }
    }
    var name: String {
        switch self {
        case .transcriber: return "SpeechTranscriber"
        case .dictation: return "DictationTranscriber"
        }
    }

    /// Pick the best available module, reserve its locale, and download its
    /// on-device assets when missing. live=true picks a preset with volatile
    /// (partial) results for the live view; live=false picks the time-indexed
    /// preset for saved files. Returns the module plus whether this call
    /// created the locale reservation (and therefore must release it).
    static func prepare(live: Bool, status: (String) -> Void = { _ in }) async throws -> (AnalyzerModule, Bool) {
        let wanted = LanguageStore.speechLocale
        if SpeechTranscriber.isAvailable,
           let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) {
            let created = try await AssetInventory.reserve(locale: locale)
            let t = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [t]) {
                    status("Downloading the on-device speech model (first run only)…")
                    try await request.downloadAndInstall()
                }
            } catch {
                if created { _ = await AssetInventory.release(reservedLocale: locale) }
                throw error
            }
            return (.transcriber(t, locale), created)
        }
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: wanted) {
            let created = try await AssetInventory.reserve(locale: locale)
            let d = DictationTranscriber(locale: locale, preset: live ? .progressiveLongDictation : .timeIndexedLongDictation)
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [d]) {
                    status("Downloading the on-device speech model (first run only)…")
                    try await request.downloadAndInstall()
                }
            } catch {
                if created { _ = await AssetInventory.release(reservedLocale: locale) }
                throw error
            }
            return (.dictation(d, locale), created)
        }
        throw AnalyzerEngineError.noSupportedModule
    }
}

/// Live transcription channel backed by SpeechAnalyzer (macOS 26+). See
/// AnalyzerModule for the module policy. Buffers captured while the engine
/// prepares (first run downloads the model) are queued and flushed when ready;
/// the wav on disk is always the full-fidelity fallback.
@available(macOS 26.0, *)
final class AnalyzerChannelTranscriber: LiveChannelTranscribing {
    typealias Channel = ChannelTranscriber.Channel
    private typealias InputContinuation = AsyncStream<AnalyzerInput>.Continuation

    let channel: Channel
    var onFinal: (String, TimeInterval) -> Void = { _, _ in }
    var onPartial: (String) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    var onFatalError: (String) -> Void = { _ in }
    var onStatus: (String) -> Void = { _ in }

    private let lock = NSLock()
    private var gate = AnalyzerStartupGate<AVAudioPCMBuffer>()
    private var started = false
    private var meetingStart = Date()
    private var analyzer: SpeechAnalyzer?
    private var continuation: InputContinuation?
    private var converter: AnalyzerBufferConverter?
    private var resultTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var reservation: Locale?

    init(channel: Channel) {
        self.channel = channel
    }

    func start(meetingStart: Date) {
        lock.withLock {
            // An engine belongs to one recording. Callers create a new engine
            // for the next recording rather than racing the old async task.
            guard !started, !gate.isStopped else { return }
            started = true
            self.meetingStart = meetingStart
            startTask = Task { [weak self] in
                await self?.startAsync()
            }
        }
    }

    private var isStopped: Bool { lock.withLock { gate.isStopped } }

    private func startAsync() async {
        // Until the engine is installed under the lock, startup owns these.
        // If stop wins any await, the uninstalled engine/locale is cleaned up
        // by this task rather than republishing an already-stopped session.
        var provisionalAnalyzer: SpeechAnalyzer?
        var provisionalContinuation: InputContinuation?
        var provisionalReservation: Locale?
        defer {
            provisionalContinuation?.finish()
            Self.cancelAndRelease(analyzer: provisionalAnalyzer, locale: provisionalReservation)
        }
        do {
            try Task.checkCancellation()
            let (module, created) = try await AnalyzerModule.prepare(live: true) { [weak self] status in
                guard let self, !self.isStopped else { return }
                self.onStatus(status)
            }
            if created { provisionalReservation = module.locale }
            try Task.checkCancellation()
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module.speechModule]) else {
                throw AnalyzerEngineError.noCompatibleFormat
            }
            try Task.checkCancellation()
            let analyzer = SpeechAnalyzer(modules: [module.speechModule])
            provisionalAnalyzer = analyzer
            let (inputSequence, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
            provisionalContinuation = continuation
            try await analyzer.start(inputSequence: inputSequence)
            try Task.checkCancellation()

            let installed = lock.withLock {
                guard gate.activate() else { return false }
                self.analyzer = analyzer
                self.continuation = continuation
                self.converter = AnalyzerBufferConverter(outputFormat: format)
                self.reservation = provisionalReservation
                provisionalAnalyzer = nil
                provisionalContinuation = nil
                provisionalReservation = nil
                return true
            }
            guard installed else { return }
            let results = consumeResults(module)
            let added = lock.withLock {
                guard !gate.isStopped else { return false }
                resultTask = results
                return true
            }
            guard added else { results.cancel(); return }
            drainPending(continuation: continuation, analyzer: analyzer)
            if !isStopped {
                NSLog("CedarNotes: SpeechAnalyzer channel ready (%@, module %@, %.0fHz)", channel.rawValue, module.name, format.sampleRate)
            }
        } catch is CancellationError {
            // Recording stopped while the engine was preparing.
        } catch {
            guard !isStopped else { return }
            NSLog("CedarNotes: SpeechAnalyzer failed to start (%@): %@", channel.rawValue, error.localizedDescription)
            onFatalError("Live transcription could not start (\(error.localizedDescription)). Audio is still being saved; transcribe it after the call from the meeting view.")
        }
    }

    private func consumeResults(_ module: AnalyzerModule) -> Task<Void, Never> {
        switch module {
        case .transcriber(let t, _):
            return Task { [weak self] in
                do {
                    for try await r in t.results {
                        self?.receive(String(r.text.characters), isFinal: r.isFinal, start: CMTimeGetSeconds(r.range.start))
                    }
                } catch is CancellationError {
                } catch {
                    guard let self, !self.isStopped else { return }
                    self.onError("speech analyzer stream ended: \(error.localizedDescription)")
                }
            }
        case .dictation(let d, _):
            return Task { [weak self] in
                do {
                    for try await r in d.results {
                        self?.receive(String(r.text.characters), isFinal: r.isFinal, start: CMTimeGetSeconds(r.range.start))
                    }
                } catch is CancellationError {
                } catch {
                    guard let self, !self.isStopped else { return }
                    self.onError("speech analyzer stream ended: \(error.localizedDescription)")
                }
            }
        }
    }

    private func drainPending(continuation: InputContinuation, analyzer: SpeechAnalyzer) {
        while true {
            switch lock.withLock({ gate.nextBatch() }) {
            case .buffers(let queued): for buffer in queued { feed(buffer) }
            case .finish:
                finishInput(continuation: continuation, analyzer: analyzer)
                return
            case .ready, .inactive: return
            }
        }
    }

    private func receive(_ raw: String, isFinal: Bool, start: Double) {
        let origin = lock.withLock { gate.isStopped ? nil : meetingStart }
        guard let origin else { return }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if isFinal {
            onFinal(text, start.isFinite && start >= 0 ? start : Date().timeIntervalSince(origin))
        } else {
            onPartial(text)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        if lock.withLock({ gate.append(buffer) }) == .forward { feed(buffer) }
    }

    private func feed(_ buffer: AVAudioPCMBuffer) {
        let pipes = lock.withLock { (converter, continuation) }
        guard let converter = pipes.0, let continuation = pipes.1 else { return }
        do {
            let out = try converter.convert(buffer)
            guard out.frameLength > 0 else { return }
            continuation.yield(AnalyzerInput(buffer: out))
        } catch {
            guard !isStopped else { return }
            onError("audio conversion: \(error.localizedDescription)")
        }
    }

    private func finishInput(continuation: InputContinuation, analyzer: SpeechAnalyzer) {
        continuation.finish()
        Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
    }

    func endAudio() {
        let pair: (InputContinuation, SpeechAnalyzer)? = lock.withLock {
            guard gate.end(), let continuation, let analyzer else { return nil }
            return (continuation, analyzer)
        }
        if let pair { finishInput(continuation: pair.0, analyzer: pair.1) }
    }

    func stop() {
        let state = lock.withLock {
            gate.stop()
            let state = (startTask, resultTask, continuation, analyzer, reservation)
            self.startTask = nil
            self.resultTask = nil
            self.continuation = nil
            self.analyzer = nil
            self.converter = nil
            self.reservation = nil
            return state
        }
        state.0?.cancel()
        state.1?.cancel()
        state.2?.finish()
        Self.cancelAndRelease(analyzer: state.3, locale: state.4)
    }

    private static func cancelAndRelease(analyzer: SpeechAnalyzer?, locale: Locale?) {
        guard analyzer != nil || locale != nil else { return }
        Task {
            if let analyzer { await analyzer.cancelAndFinishNow() }
            if let locale { _ = await AssetInventory.release(reservedLocale: locale) }
        }
    }
}

#else
// Pre-Xcode-26 toolchains (the macOS 15 CI runners) do not have the
// SpeechAnalyzer SDK types at all: compile a stub that simply reports the
// engine unavailable so every caller falls back to the classic recognizer.
// Shipping builds come from build.yml on a macos-26 runner (Xcode 26), which
// compiles the real engine above; runtime use is additionally gated by
// @available(macOS 26).
final class AnalyzerChannelTranscriber: LiveChannelTranscribing {
    typealias Channel = ChannelTranscriber.Channel
    let channel: Channel
    var onFinal: (String, TimeInterval) -> Void = { _, _ in }
    var onPartial: (String) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    var onFatalError: (String) -> Void = { _ in }
    var onStatus: (String) -> Void = { _ in }
    init(channel: Channel) { self.channel = channel }
    func start(meetingStart: Date) {}
    func append(_ buffer: AVAudioPCMBuffer) {}
    func endAudio() {}
    func stop() {}
}
#endif
