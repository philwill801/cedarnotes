import Foundation

/// Exports the CedarNotes library to open formats: one Markdown file per
/// meeting plus a single JSON document with everything. Foundation-only,
/// fully local; nothing leaves the Mac except the files the user asked for.
struct ExportSegment {
    var t: TimeInterval
    var channel: String
    var text: String
}

struct ExportMeeting {
    var title: String
    var appName: String
    var startedAt: Date
    var endedAt: Date?
    var summary: String
    var segments: [ExportSegment]
}

enum NotesExporter {

    /// One Markdown document per meeting: YAML frontmatter, summary, transcript.
    static func markdown(_ meeting: ExportMeeting) -> String {
        var out = "---\n"
        out += "title: \"\(meeting.title.replacingOccurrences(of: "\"", with: "\\\""))\"\n"
        out += "date: \(iso(meeting.startedAt))\n"
        out += "source: \(meeting.appName)\n"
        if let duration = durationMinutes(meeting) {
            out += "duration_minutes: \(duration)\n"
        }
        out += "---\n\n"
        out += "# \(meeting.title)\n\n"
        if !meeting.summary.isEmpty {
            out += "## Summary\n\n\(meeting.summary)\n\n"
        }
        out += "## Transcript\n\n"
        for segment in meeting.segments {
            out += "[\(clock(segment.t))] \(segment.channel): \(segment.text)\n"
        }
        return out
    }

    /// The whole library as one pretty-printed JSON document.
    static func jsonDocument(_ meetings: [ExportMeeting]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(meetings.map(EncodableMeeting.init))
    }

    /// Safe per-meeting file name: "2026-11-30 14-05 Q3 Planning.md"
    static func filename(_ meeting: ExportMeeting) -> String {
        let stampFormatter = DateFormatter()
        stampFormatter.dateFormat = "yyyy-MM-dd HH-mm"
        let stamp = stampFormatter.string(from: meeting.startedAt)
        var title = meeting.title
            .replacingOccurrences(of: #"[/\\:*?"<>|]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if title.count > 80 { title = String(title.prefix(80)) }
        if title.isEmpty { title = "meeting" }
        return "\(stamp) \(title).md"
    }

    static func clock(_ t: TimeInterval) -> String {
        let total = max(0, Int(t))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    private static func durationMinutes(_ meeting: ExportMeeting) -> Int? {
        guard let endedAt = meeting.endedAt else { return nil }
        return max(0, Int(endedAt.timeIntervalSince(meeting.startedAt) / 60))
    }

    private static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// JSONEncoder bridge (structs stay simple value types for testing).
    private struct EncodableMeeting: Encodable {
        let title: String
        let appName: String
        let startedAt: Date
        let endedAt: Date?
        let summary: String
        let segments: [EncodableSegment]

        init(_ meeting: ExportMeeting) {
            title = meeting.title
            appName = meeting.appName
            startedAt = meeting.startedAt
            endedAt = meeting.endedAt
            summary = meeting.summary
            segments = meeting.segments.map(EncodableSegment.init)
        }
    }

    private struct EncodableSegment: Encodable {
        let t: TimeInterval
        let channel: String
        let text: String

        init(_ segment: ExportSegment) {
            t = segment.t
            channel = segment.channel
            text = segment.text
        }
    }
}
