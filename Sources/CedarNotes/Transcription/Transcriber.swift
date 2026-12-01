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
    /// Test-only: skip the on-device requirement (server recognition diagnostic).
    var forceServerRecognition = false
    /// User switch (default OFF): may this channel fall back to Apple's server-based
    /// speech recognition when on-device recognition is unavailable? When false the
    /// app is strict on-device and surfaces the fix instead of sending audio out.
    var allowServerFallback = UserDefaults.standard.bool(forKey: "allowServerSpeech")
    /// Terminal recognition failure the user must act on (strict on-device mode
    /// with Dictation disabled). Called once, then this channel stops listening.
    var onFatalError: (String) -> Void = { _ in }
    /// True once on-device recognition proved unavailable at runtime (Siri/Dictation
    /// disabled) and this channel fell back to Apple's server recognition (free).
    private(set) var usingServerRecognition = false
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
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let recognizer, recognizer.isAvailable else {
            NSLog("CedarNotes: speech recognizer unavailable")
            return
        }
        self.recognizer = recognizer
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if !forceServerRecognition, !usingServerRecognition, recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        currentRequiresOnDevice = request.requiresOnDeviceRecognition
        if #available(macOS 13, *) {
            request.addsPunctuation = true
        }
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
                    // is disabled on this Mac.
                    if self.allowServerFallback, !self.usingServerRecognition {
                        // User opted in: fall back to Apple's server-based recognition
                        // (free) so transcription keeps working. The flag lets callers
                        // surface which mode produced the transcript.
                        NSLog("CedarNotes: on-device recognition unavailable (Siri/Dictation disabled); falling back to server recognition (user enabled)")
                        self.usingServerRecognition = true
                        self.restart()
                    } else if !self.allowServerFallback {
                        // Strict on-device mode: tell the user how to fix it and stop
                        // listening instead of restart-looping on a request that can
                        // never succeed on this machine.
                        NSLog("CedarNotes: on-device recognition unavailable (Siri/Dictation disabled); server fallback is off")
                        self.onFatalError("On-device transcription needs Dictation. Enable it in System Settings > General > Keyboard, or turn on 'Allow server speech recognition' in CedarNotes.")
                        self.stopTaskOnly()
                    }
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
