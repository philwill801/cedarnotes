import Foundation
import Speech

/// Re-transcribes a saved call recording from disk, on-device, into the meeting's
/// transcript. Used when live transcription captured nothing (e.g. Dictation was
/// off during the call) and for recovering any meeting whose audio exists but
/// whose transcript is empty.
enum OfflineTranscriber {
    enum Outcome {
        case segmentsAdded(Int)
        case unavailable(String)
    }

    static func transcribe(meetingId: Int64, audioURL: URL) async -> Outcome {
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            return .unavailable("No audio file found for this meeting.")
        }
        // Preferred engine on macOS 26+: SpeechAnalyzer's own on-device model,
        // which does NOT need the Dictation setting (Phil's requirement,
        // 2026-12-02). nil means the engine cannot run here at all; only then
        // fall through to the classic recognizer (which does need Dictation).
        if #available(macOS 26.0, *) {
            if let outcome = await transcribeWithSpeechAnalyzer(meetingId: meetingId, audioURL: audioURL) {
                return outcome
            }
            NSLog("CedarNotes: SpeechAnalyzer unavailable for saved-audio transcribe; trying classic recognizer")
        }
        let status = await ChannelTranscriber.requestAuthorization()
        guard status == .authorized else {
            return .unavailable("Speech recognition is not authorized; allow CedarNotes in System Settings > Privacy & Security > Speech Recognition.")
        }
        guard ChannelTranscriber.onDeviceSupported else {
            return .unavailable("On-device transcription needs Dictation. Turn it on in System Settings > General > Keyboard > Dictation, then transcribe again.")
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), recognizer.isAvailable else {
            return .unavailable("Speech recognition is unavailable on this Mac right now.")
        }

        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.shouldReportPartialResults = false
        // Strict on-device by design (Phil's decision): never Apple servers.
        request.requiresOnDeviceRecognition = true
        if #available(macOS 13, *) { request.addsPunctuation = true }

        final class Box: @unchecked Sendable {
            var task: SFSpeechRecognitionTask?
            var resumed = false
        }
        let box = Box()

        return await withCheckedContinuation { cont in
            box.task = recognizer.recognitionTask(with: request) { result, error in
                if box.resumed { return }
                if let error {
                    box.resumed = true
                    box.task = nil
                    cont.resume(returning: .unavailable("Transcription failed: \(error.localizedDescription)"))
                    return
                }
                guard let result, result.isFinal else { return }
                box.resumed = true
                box.task = nil
                let pieces = chunk(result.bestTranscription.segments)
                for piece in pieces {
                    Database.shared.addSegment(meetingId: meetingId, t: piece.t, channel: "Others", text: piece.text)
                }
                cont.resume(returning: pieces.isEmpty
                    ? .unavailable("Nothing was transcribed from the audio.")
                    : .segmentsAdded(pieces.count))
            }
        }
    }

#if compiler(>=6.2)
    /// SpeechAnalyzer file transcription (macOS 26+): one timestamped row per
    /// finalized utterance, entirely on-device, no Dictation setting involved.
    /// Returns nil only when the engine cannot run on this Mac at all.
    @available(macOS 26.0, *)
    static func transcribeWithSpeechAnalyzer(meetingId: Int64, audioURL: URL) async -> Outcome? {
        guard SpeechTranscriber.isAvailable else { return nil }
        do {
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else { return nil }
            let createdReservation = try await AssetInventory.reserve(locale: locale)
            defer {
                if createdReservation {
                    Task { await AssetInventory.release(reservedLocale: locale) }
                }
            }
            let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                NSLog("CedarNotes: downloading SpeechTranscriber assets for saved-audio transcribe")
                try await request.downloadAndInstall()
            }
            let audioFile = try AVAudioFile(forReading: audioURL)
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let collector = Task { () -> [(text: String, t: TimeInterval)] in
                var rows: [(text: String, t: TimeInterval)] = []
                do {
                    for try await result in transcriber.results where result.isFinal {
                        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { continue }
                        let start = CMTimeGetSeconds(result.range.start)
                        rows.append((text, start.isFinite && start >= 0 ? start : 0))
                    }
                } catch {
                    NSLog("CedarNotes: SpeechAnalyzer file results stream ended: %@", error.localizedDescription)
                }
                return rows
            }
            do {
                try await analyzer.start(inputAudioFile: audioFile, finishAfterFile: true)
            } catch {
                await analyzer.cancelAndFinishNow()
                collector.cancel()
                return .unavailable("On-device transcription of the saved audio failed: \(error.localizedDescription)")
            }
            let rows = await collector.value
            for row in rows {
                Database.shared.addSegment(meetingId: meetingId, t: row.t, channel: "Others", text: row.text)
            }
            return rows.isEmpty
                ? .unavailable("Nothing was transcribed from the audio.")
                : .segmentsAdded(rows.count)
        } catch {
            return .unavailable("The on-device speech model could not be prepared: \(error.localizedDescription)")
        }
    }
#else
    @available(macOS 26.0, *)
    static func transcribeWithSpeechAnalyzer(meetingId: Int64, audioURL: URL) async -> Outcome? {
        // Pre-Xcode-26 toolchain: no SpeechAnalyzer SDK types; engine absent.
        nil
    }
#endif

    /// Group raw word segments into utterance rows: a new row on a pause over
    /// 1.2s or once a row passes ~400 characters. Rows carry the timestamp of
    /// their first word so the speaker splitter can align them to diarization.
    private static func chunk(_ segments: [SFTranscriptionSegment]) -> [(text: String, t: TimeInterval)] {
        var rows: [(text: String, t: TimeInterval)] = []
        var current = ""
        var currentStart: TimeInterval = 0
        var lastEnd: TimeInterval = 0
        for seg in segments {
            let word = seg.substring
            if current.isEmpty {
                current = word
                currentStart = seg.timestamp
            } else if seg.timestamp - lastEnd > 1.2 || current.count > 400 {
                rows.append((current.trimmingCharacters(in: .whitespacesAndNewlines), currentStart))
                current = word
                currentStart = seg.timestamp
            } else {
                current += word.hasPrefix(" ") || word.count <= 1 ? word : " " + word
            }
            lastEnd = seg.timestamp + seg.duration
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { rows.append((tail, currentStart)) }
        return rows
    }
}
