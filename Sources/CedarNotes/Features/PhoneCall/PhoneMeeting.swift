import Foundation
import AVFoundation

struct PhoneMeeting {
    static let source = RecordedAudioSource.speakerphone

    struct Transcription {
        let added: Int
        let message: String
    }

    @MainActor
    static func transcribe(meetingID: Int64, encryptedParts: [URL]) async -> Transcription {
        guard Database.shared.segments(meetingId: meetingID).isEmpty else {
            return .init(added: 0, message: "Existing transcript and speaker edits were left unchanged.")
        }
        guard QuoteAudioClock.intactSequence(encryptedParts.map(\.lastPathComponent), meetingID: meetingID) else {
            return .init(added: 0, message: "Some recording parts are missing or out of order. The audio present was kept.")
        }
        let isPhone = Database.shared.meetings().first(where: { $0.id == meetingID })?.appName == RecordedAudioSource.speakerphone
        let model = isPhone ? await loadSpeakerModel(parts: encryptedParts) : nil
        let policy = PhoneSpeakerPolicy(windows: model?.windows ?? [], uncertain: model?.uncertain ?? [])
        var offset: TimeInterval = 0
        var staged: [PhoneTranscriptRow] = []
        var note = ""
        for wav in encryptedParts {
            do {
                let part = try await AudioVault.withPhonePlaintext(for: wav) { url in
                    let file = try AVAudioFile(forReading: url)
                    let duration = Double(file.length) / file.fileFormat.sampleRate
                    guard duration.isFinite, duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
                    var rows: [PhoneTranscriptRow] = []
                    let result = await OfflineTranscriber.transcribe(meetingId: meetingID, audioURL: url) { row in
                        if let mapped = PhoneTranscriptRow.recognized(text: row.text, start: row.t, end: row.end,
                                                                      partDuration: duration, partOffset: offset,
                                                                      speakerPolicy: policy) {
                            rows.append(mapped)
                        }
                    }
                    return (duration, rows, result)
                }
                offset += part.0
                staged += part.1
                if case let .unavailable(reason) = part.2,
                   reason != OfflineTranscriber.noSpeechMessage { note = reason }
                if case .segmentsAdded(let count) = part.2, count > part.1.count {
                    note = "Some text had unreliable audio timestamps."
                }
            } catch {
                return .init(added: 0, message: "Some encrypted audio could not be verified. The audio was kept and no incomplete transcript was written.")
            }
        }
        if !note.isEmpty {
            return .init(added: 0, message: "Audio saved. No partial transcript was written, so you can try again. " + note)
        }
        guard !staged.isEmpty else { return .init(added: 0, message: note.isEmpty ? "The audio is saved, but nothing was transcribed." : note) }
        guard Database.shared.saveAudioTranscriptIfEmpty(meetingID: meetingID, rows: staged) else {
            return .init(added: 0, message: "The transcript could not be saved. The recording was kept and existing edits were not changed.")
        }
        let uncertain = staged.contains { $0.speaker == PhoneSpeakerPolicy.unassigned }
        return .init(added: staged.count, message: uncertain ? "Transcript saved. Unclear voices are marked Speaker uncertain." : "Speakerphone transcript saved.")
    }

    private static func loadSpeakerModel(parts: [URL]) async -> PhoneSpeakerPolicy.ModelOutput? {
        guard SpeakerSplitter.isReady() else { return nil }
        return await Task.detached(priority: .utility) {
            let joined = try? EncryptedPhoneChunks.joinedWAV(partCount: parts.count) { i in
                try AudioVault.phoneWAV(for: parts[i])
            }
            guard let joined else { return nil as PhoneSpeakerPolicy.ModelOutput? }
            return try? await AudioVault.withPhoneWAV(joined) { try await SpeakerSplitter.phoneWindows(at: $0) }
        }.value
    }

}
