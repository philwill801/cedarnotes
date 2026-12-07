import Foundation

/// Turns pasted or saved transcript text (VTT, SRT, TXT, Zoom, Teams) into a
/// finished meeting in the CedarNotes library. Fully local.
enum TranscriptImport {

    struct Result {
        var meetingId: Int64
        var segments: Int
        var title: String
        var format: TranscriptFormat
    }

    enum Failure: Error, Equatable {
        case noSpeech
        case duplicate
    }

    /// Which library source label a format gets (matches the app's existing
    /// "Zoom" / "Granola" / "Note" conventions).
    static func sourceLabel(_ format: TranscriptFormat) -> String {
        switch format {
        case .vtt: return "Zoom"      // Zoom and Teams both export WebVTT
        case .srt: return "Transcript"
        case .teamsText: return "Teams"
        case .plain: return "Note"
        }
    }

    /// Import pasted text as a meeting. Throws Failure.noSpeech when nothing
    /// parseable was found, Failure.duplicate when the same title+date exists.
    @discardableResult
    static func importText(_ text: String, title rawTitle: String, date: Date) throws -> Result {
        let format = TranscriptParsers.detect(text)
        let cues = TranscriptParsers.merged(TranscriptParsers.parse(text))
        guard !cues.isEmpty else { throw Failure.noSpeech }

        var title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            title = "Imported transcript " + date.formatted(date: .abbreviated, time: .shortened)
        }
        if Database.shared.meetingExists(title: title, startedAt: date) { throw Failure.duplicate }

        let lastEnd = cues.map(\.end).max() ?? 0
        let ended = lastEnd > 0 ? date.addingTimeInterval(lastEnd) : nil
        let id = Database.shared.createImportedMeeting(
            title: title,
            appName: sourceLabel(format),
            startedAt: date,
            endedAt: ended
        )
        for cue in cues {
            Database.shared.addSegment(meetingId: id, t: cue.start, channel: cue.speaker, text: cue.text)
        }
        return Result(meetingId: id, segments: cues.count, title: title, format: format)
    }

    /// Import a .vtt / .srt / .txt file picked by the user.
    @discardableResult
    static func importFile(_ url: URL) throws -> Result {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw Failure.noSpeech }
        let title = url.deletingPathExtension().lastPathComponent
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        let date = values?.creationDate ?? values?.contentModificationDate ?? Date()
        return try importText(text, title: title, date: date)
    }
}
