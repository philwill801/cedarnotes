import Foundation

/// Review-only anonymous labels from the saved remote-audio clock. Never edits
/// transcript text, stores names/voiceprints, or enables guessing during a call.
@MainActor
struct AnonymousSpeakerPreview {
    let labels: [Int64: String]
    let message: String

    static func run(meetingID: Int64, segments: [Segment]) async -> Self {
        guard SpeakerSplitter.isReady(), segments.contains(where: { $0.channel == "Others" }) else {
            return .init(labels: [:], message: "No unlabeled remote transcript is available to preview.")
        }
        let rows = segments.map {
            AnonymousAnchorPolicy.LiveRow(id: $0.id, text: $0.text, isUnlabeledRemote: $0.channel == "Others")
        }
        let parts = AudioParts.parts(meetingId: meetingID, in: Database.audioDirectory())
        guard QuoteAudioClock.intactSequence(parts.map(\.lastPathComponent), meetingID: meetingID) else {
            return .init(labels: [:], message: "Preview needs a complete saved recording from one capture. No labels were changed.")
        }
        let verification = Task.detached(priority: .utility) {
            try EncryptedPhoneChunks.joinedWAV(partCount: parts.count) { i in
                try Task.checkCancellation()
                return try AudioVault.phoneWAV(for: parts[i])
            }
        }
        let verified = await withTaskCancellationHandler(operation: { await verification.result }, onCancel: { verification.cancel() })
        guard !Task.isCancelled else { return .init(labels: [:], message: "") }
        guard case let .success(audio) = verified, let frames = try? EncryptedPhoneChunks.frameCount(audio) else {
            return .init(labels: [:], message: "Preview needs verified system audio up to 30 minutes long. No labels were changed.")
        }
        do {
            return try await AudioVault.withPhoneWAV(audio) { url in
                let model = try await SpeakerSplitter.phoneWindows(at: url)
                try Task.checkCancellation()
                var offline: [AnonymousAnchorPolicy.OfflineRow] = []
                let result = await OfflineTranscriber.transcribe(meetingId: meetingID, audioURL: url) { row in
                    offline.append(.init(text: row.text, start: row.t, end: row.end))
                }
                try Task.checkCancellation()
                guard case .segmentsAdded = result else {
                    return .init(labels: [:], message: "On-device transcription did not find timed remarks. No labels were changed.")
                }
                let policy = PhoneSpeakerPolicy(windows: model.windows, uncertain: model.uncertain)
                let labels = AnonymousAnchorPolicy.proposals(live: rows, offline: offline,
                                                             duration: Double(frames) / 16000, attribution: policy)
                return .init(labels: labels, message: labels.isEmpty
                    ? "No remarks matched a unique speaker with enough evidence. No labels were changed."
                    : "Preview only. Unclear remarks are left unmarked; existing labels are unchanged.")
            }
        } catch {
            return .init(labels: [:], message: Task.isCancelled ? "" : "Anonymous speaker preview could not finish. No labels were changed.")
        }
    }
}
