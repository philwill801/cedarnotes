import Foundation
import Speech
import AVFoundation

/// One live transcription channel ("You" or "Others") backed by Apple's on-device Speech framework.
final class ChannelTranscriber {
    enum Channel: String {
        case you = "You"
        case others = "Others"
    }

    let channel: Channel
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var meetingStart: Date = Date()
    private var stopped = false

    /// Finalized utterances: (text, seconds since meeting start)
    var onFinal: (String, TimeInterval) -> Void = { _, _ in }
    /// Latest partial utterance for the live view.
    var onPartial: (String) -> Void = { _ in }
    /// Diagnostic hook: recognition task errors, reported before the auto-restart.
    var onError: (String) -> Void = { _ in }
    /// Terminal recognition failure the user must act on: on-device recognition
    /// cannot run on this machine (Siri/Dictation disabled). CedarNotes is strict
    /// on-device by design (Phil's decision): no server fallback exists. Called
    /// once, then this channel stops listening.
    var onFatalError: (String) -> Void = { _ in }
    /// Progress worth showing in the window. Unused by this engine.
    var onStatus: (String) -> Void = { _ in }
    private var currentRequiresOnDevice = false
    private var callbackCount = 0

    static var onDeviceSupported: Bool {
        SFSpeechRecognizer(locale: Locale(identifier: "en-US"))?.supportsOnDeviceRecognition ?? false
    }

    init(channel: Channel) {
        self.channel = channel
    }

    static func requestAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
    }

    func start(meetingStart: Date) {
        self.meetingStart = meetingStart
        stopped = false
        let recognizer = SFSpeechRecognizer(locale: LanguageStore.speechLocale)
        guard let recognizer, recognizer.isAvailable else {
            NSLog("CedarNotes: speech recognizer unavailable")
            onFatalError("Speech recognition is unavailable on this Mac. Turn on Dictation (System Settings > General > Keyboard > Dictation), then start recording again.")
            return
        }
        self.recognizer = recognizer
        // Strict on-device by design (Phil's decision): never fall back to Apple's
        // servers. If on-device recognition cannot run, say so loudly instead of
        // silently producing nothing (or worse, transcribing off-device).
        guard recognizer.supportsOnDeviceRecognition else {
            NSLog("CedarNotes: on-device speech recognition not supported (Dictation off?)")
            onFatalError("On-device transcription needs Dictation. Turn it on in System Settings > General > Keyboard > Dictation, then start recording again.")
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        currentRequiresOnDevice = true
        if #available(macOS 13, *) {
            request.addsPunctuation = true
        }
        let vocab = LanguageStore.contextualStrings()
        if !vocab.isEmpty { request.contextualStrings = vocab }
        self.request = request
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self, !self.stopped else { return }
            self.callbackCount += 1
            if self.callbackCount <= 3 {
                NSLog("CedarNotes: recognition callback #%d (result %@, error %@)",
                      self.callbackCount,
                      result == nil ? "nil" : "present",
                      error == nil ? "nil" : "present")
            }
            if let result {
                let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                let t = Date().timeIntervalSince(self.meetingStart)
                if result.isFinal {
                    self.onFinal(text, t)
                } else {
                    self.onPartial(text)
                }
            }
            if let error {
                // Recognition tasks end after long silences; restart to keep listening.
                self.onError(String(describing: error))
                let nsError = error as NSError
                if self.currentRequiresOnDevice, nsError.domain == "kLSRErrorDomain", nsError.code == 201 {
                    // On-device speech assets are unavailable because Siri/Dictation
                    // is disabled on this Mac. Strict on-device by design: tell the
                    // user how to fix it and stop listening instead of
                    // restart-looping on a request that can never succeed here.
                    NSLog("CedarNotes: on-device recognition unavailable (Siri/Dictation disabled)")
                    self.onFatalError("On-device transcription needs Dictation. Turn it on in System Settings > General > Keyboard > Dictation, then start recording again.")
                    self.stopTaskOnly()
                    return
                }
                self.restart()
            }
        }
    }

    private func restart() {
        guard !stopped else { return }
        let startDate = meetingStart
        stopTaskOnly()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.start(meetingStart: startDate)
        }
    }

    /// Signal end of audio; final results arrive asynchronously.
    func endAudio() {
        request?.endAudio()
    }

    private func stopTaskOnly() {
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard !stopped else { return }
        request?.append(buffer)
    }

    /// Flush and finish. Call endAudio() first and wait ~1s so final results land.
    func stop() {
        stopped = true
        task?.cancel()
        task = nil
        request = nil
    }
}

extension ChannelTranscriber: LiveChannelTranscribing {}
