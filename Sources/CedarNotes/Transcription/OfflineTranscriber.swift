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
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            return .unavailable("No audio file found for this meeting.")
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
