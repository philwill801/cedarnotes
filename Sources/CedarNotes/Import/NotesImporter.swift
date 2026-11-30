import Foundation

/// Imports old call notes from Granola and Zoom into the CedarNotes library.
/// Foundation-only, fully local: no network, no accounts, no tokens.
struct ImportedSegment {
    var t: TimeInterval
    var channel: String
    var text: String
}

struct ImportedMeeting {
    var title: String
    var appName: String
    var date: Date
    var endDate: Date?
    var segments: [ImportedSegment]
    var noteText: String?
}

enum NotesImporter {

    // MARK: - Entry points

    /// Default Granola cache location on macOS.
    static var defaultGranolaCacheURL: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Granola/cache-v3.json")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Default Zoom local-recordings folder on macOS.
    static var defaultZoomFolderURL: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/Zoom")
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue ? url : nil
    }

    /// Collect every importable meeting from the given files and/or folders.
    static func collect(from urls: [URL]) -> [ImportedMeeting] {
        var files: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) {
                    for case let file as URL in enumerator {
                        files.append(file)
                    }
                }
            } else {
                files.append(url)
            }
        }

        var meetings: [ImportedMeeting] = []
        for file in files {
            let name = file.lastPathComponent.lowercased()
            switch file.pathExtension.lowercased() {
            case "json" where name == "cache-v3.json":
                meetings.append(contentsOf: parseGranolaCache(file))
            case "vtt":
                if let meeting = parseVTT(file) { meetings.append(meeting) }
            case "md", "markdown", "txt":
                if let meeting = parsePlainNote(file) { meetings.append(meeting) }
            default:
                continue
            }
        }
        return meetings.sorted { $0.date < $1.date }
    }

    // MARK: - Granola cache (~/Library/Application Support/Granola/cache-v3.json)

    /// Double-JSON structure: outer {"cache": "<string>"}, inner has
    /// state.documents (id -> metadata) and state.transcripts (id -> [segments]).
    static func parseGranolaCache(_ url: URL) -> [ImportedMeeting] {
        guard
            let data = try? Data(contentsOf: url),
            let outer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let cacheString = outer["cache"] as? String,
            let innerData = cacheString.data(using: .utf8),
            let inner = try? JSONSerialization.jsonObject(with: innerData) as? [String: Any],
            let state = inner["state"] as? [String: Any]
        else { return [] }

        let documents = state["documents"] as? [String: Any] ?? [:]
        let transcripts = state["transcripts"] as? [String: Any] ?? [:]

        var meetings: [ImportedMeeting] = []
        for (docId, transcriptAny) in transcripts {
            guard let rawSegments = transcriptAny as? [[String: Any]], !rawSegments.isEmpty else { continue }
            // Prefer final segments when any exist; partials duplicate them.
            let finals = rawSegments.filter { ($0["is_final"] as? Bool) == true }
            let chosen = finals.isEmpty ? rawSegments : finals

            let doc = documents[docId] as? [String: Any]
            var starts: [Date] = []
            var ends: [Date] = []
            var parsed: [(Date, Date, String, String)] = [] // (start, end, channel, text)
            for seg in chosen {
                guard
                    let startString = seg["start_timestamp"] as? String,
                    let start = parseISO(startString),
                    let text = (seg["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !text.isEmpty
                else { continue }
                let source = (seg["source"] as? String) ?? "system"
                let channel = source == "microphone" ? "You" : "Others"
                let end = (seg["end_timestamp"] as? String).flatMap(parseISO) ?? start
                starts.append(start)
                ends.append(end)
                parsed.append((start, end, channel, text))
            }
            guard let meetingStart = starts.min(), !parsed.isEmpty else { continue }

            var title = (doc?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if title.isEmpty {
                title = "Granola meeting " + meetingStart.formatted(date: .abbreviated, time: .shortened)
            }

            let segments = merge(parsed.map {
                (t: $0.0.timeIntervalSince(meetingStart), end: $0.1.timeIntervalSince(meetingStart), channel: $0.2, text: $0.3)
            })
            let lastEnd = ends.max()
            meetings.append(ImportedMeeting(
                title: title,
                appName: "Granola",
                date: meetingStart,
                endDate: lastEnd,
                segments: segments,
                noteText: nil
            ))
        }
        return meetings
    }

    // MARK: - Zoom transcripts (.vtt)

    static func parseVTT(_ url: URL) -> ImportedMeeting? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let blocks = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n\n")

        var cues: [(start: Double, end: Double, channel: String, text: String)] = []
        for block in blocks {
            var lines = block.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }
            if lines[0].hasPrefix("WEBVTT") || lines[0].hasPrefix("NOTE") { continue }
            if !lines[0].contains("-->") && lines.count > 1 {
                lines.removeFirst() // cue identifier line
            }
            guard let timing = lines.first, timing.contains("-->") else { continue }
            let halves = timing.components(separatedBy: "-->")
            guard halves.count == 2,
                  let start = parseVTTTime(halves[0].trimmingCharacters(in: .whitespaces)),
                  let end = parseVTTTime(halves[1].trimmingCharacters(in: .whitespaces)
                    .components(separatedBy: " ").first ?? "")
            else { continue }
            let text = lines.dropFirst().joined(separator: " ")
            let (channel, clean) = splitSpeaker(text)
            guard !clean.isEmpty else { continue }
            cues.append((start, end, channel, clean))
        }
        guard !cues.isEmpty else { return nil }

        let title = url.deletingPathExtension().lastPathComponent
        let date = fileDate(url)
        let merged = merge(cues.map { (t: $0.start, end: $0.end, channel: $0.channel, text: $0.text) })
        let duration = cues.map(\.end).max() ?? 0
        return ImportedMeeting(
            title: title,
            appName: "Zoom",
            date: date,
            endDate: date.addingTimeInterval(duration),
            segments: merged,
            noteText: nil
        )
    }

    /// "HH:MM:SS.mmm" or "MM:SS.mmm"
    private static func parseVTTTime(_ string: String) -> Double? {
        let parts = string.components(separatedBy: ":")
        var seconds: Double = 0
        for part in parts {
            guard let value = Double(part) else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds
    }

    /// Pull a speaker name out of Zoom cue text: "<v Name>text</v>" or "Name: text".
    private static func splitSpeaker(_ text: String) -> (String, String) {
        var working = text
        var channel = "Speaker"
        if let range = working.range(of: "^<v\\s+([^>]+)>", options: .regularExpression) {
            channel = String(working[range].dropFirst(2).dropLast().trimmingCharacters(in: .whitespaces))
            working = working.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        } else if let colon = working.range(of: ": ") {
            let prefix = String(working[..<colon.lowerBound])
            if prefix.count <= 40,
               prefix.range(of: "^[A-Za-z][A-Za-z .'\\-]*$", options: .regularExpression) != nil {
                channel = prefix
                working = String(working[colon.upperBound...])
            }
        }
        return (channel, working.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - Plain notes (.md / .txt, e.g. Granola's exported notes)

    static func parsePlainNote(_ url: URL) -> ImportedMeeting? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var body = raw
        var title = url.deletingPathExtension().lastPathComponent
        var date = fileDate(url)

        // YAML frontmatter (Granola exports carry created/updated/title).
        if body.hasPrefix("---") {
            let lines = body.components(separatedBy: "\n")
            if let close = lines[1...].firstIndex(of: "---") {
                for line in lines[1..<close] {
                    let kv = line.components(separatedBy: ":")
                    guard kv.count >= 2 else { continue }
                    let key = kv[0].trimmingCharacters(in: .whitespaces).lowercased()
                    let value = kv.dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces)
                    if (key == "created" || key == "date" || key == "created_at"), let parsed = parseISO(value) {
                        date = parsed
                    }
                    if key == "title", !value.isEmpty {
                        title = value
                    }
                }
                body = lines[(close + 1)...].joined(separator: "\n")
            }
        }

        var paragraphs: [String] = []
        for block in body.components(separatedBy: "\n\n") {
            var text = block.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("# ") {
                let heading = String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if title == url.deletingPathExtension().lastPathComponent, !heading.isEmpty {
                    title = heading
                }
                continue
            }
            text = text.replacingOccurrences(of: "^#+\\s*", with: "", options: .regularExpression)
            if !text.isEmpty { paragraphs.append(text) }
        }
        guard !paragraphs.isEmpty else { return nil }

        let note = paragraphs.joined(separator: "\n\n")
        let segments = paragraphs.map { ImportedSegment(t: 0, channel: "Note", text: $0) }
        return ImportedMeeting(
            title: title,
            appName: "Note",
            date: date,
            endDate: nil,
            segments: segments,
            noteText: note
        )
    }

    // MARK: - Shared helpers

    /// Merge consecutive same-speaker entries separated by less than 2.5 seconds.
    private static func merge(_ entries: [(t: TimeInterval, end: TimeInterval, channel: String, text: String)]) -> [ImportedSegment] {
        var out: [ImportedSegment] = []
        var lastEnd: TimeInterval = -999
        for entry in entries.sorted(by: { $0.t < $1.t }) {
            if let last = out.last, last.channel == entry.channel, entry.t - lastEnd < 2.5 {
                out[out.count - 1].text += " " + entry.text
                lastEnd = max(lastEnd, entry.end)
            } else {
                out.append(ImportedSegment(t: entry.t, channel: entry.channel, text: entry.text))
                lastEnd = entry.end
            }
        }
        return out
    }

    static func parseISO(_ string: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: string) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
    }

    private static func fileDate(_ url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        return values?.creationDate ?? values?.contentModificationDate ?? Date()
    }
}
