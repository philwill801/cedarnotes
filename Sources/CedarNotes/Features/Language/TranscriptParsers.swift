import Foundation

/// One line of a parsed transcript: offset within the call, who said it, what was said.
struct ParsedCue: Hashable {
    var start: TimeInterval
    var end: TimeInterval
    var speaker: String
    var text: String
}

enum TranscriptFormat: String {
    case vtt       // WebVTT, incl. Zoom and Teams transcript exports
    case srt       // SubRip
    case teamsText // Teams "live transcript" copy: "Name 0:05" then the line
    case plain     // anything else: paragraphs become note lines
}

/// Pure string parsers that turn pasted or saved transcripts (VTT, SRT, TXT,
/// Zoom, Teams) into cues CedarNotes can store. No file I/O here.
enum TranscriptParsers {

    // MARK: - Detection

    static func detect(_ text: String) -> TranscriptFormat {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("WEBVTT") { return .vtt }
        let lines = nonEmptyLines(trimmed)
        guard let first = lines.first else { return .plain }
        // SRT: an index number, then a timing line with " --> ".
        if Int(first) != nil, lines.count > 1, lines[1].contains("-->") { return .srt }
        // VTT without the header: a bare timing line opens the file.
        if first.contains("-->"), timestamp(first.components(separatedBy: "-->").first ?? "") != nil { return .vtt }
        // Teams text copy: at least two "Name h:mm" speaker lines.
        let speakerLines = lines.filter { teamsSpeakerLine($0) != nil }
        if speakerLines.count >= 2 { return .teamsText }
        return .plain
    }

    /// Parse with the detected format.
    static func parse(_ text: String) -> [ParsedCue] {
        switch detect(text) {
        case .vtt: return parseVTT(text)
        case .srt: return parseSRT(text)
        case .teamsText: return parseTeamsText(text)
        case .plain: return parsePlain(text)
        }
    }

    private static func nonEmptyLines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Timestamps

    /// "HH:MM:SS.mmm", "HH:MM:SS,mmm", "MM:SS.mmm", or "MM:SS" -> seconds.
    static func timestamp(_ string: String) -> Double? {
        var s = string.trimmingCharacters(in: .whitespaces)
        s = s.components(separatedBy: " ").first ?? s // drop VTT cue settings after the end time
        s = s.replacingOccurrences(of: ",", with: ".")
        let parts = s.components(separatedBy: ":")
        guard (1...3).contains(parts.count) else { return nil }
        var seconds: Double = 0
        for part in parts {
            guard let value = Double(part) else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds
    }

    // MARK: - WebVTT (Zoom, Teams exports, generic)

    static func parseVTT(_ text: String) -> [ParsedCue] {
        let blocks = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n\n")
        var cues: [ParsedCue] = []
        for block in blocks {
            var lines = block.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }
            if lines[0].hasPrefix("WEBVTT") || lines[0].hasPrefix("NOTE") || lines[0].hasPrefix("STYLE") || lines[0].hasPrefix("REGION") { continue }
            if !lines[0].contains("-->") && lines.count > 1 {
                lines.removeFirst() // optional cue identifier
            }
            guard let timing = lines.first, timing.contains("-->") else { continue }
            let halves = timing.components(separatedBy: "-->")
            guard halves.count == 2,
                  let start = timestamp(halves[0]),
                  let end = timestamp(halves[1])
            else { continue }
            let raw = lines.dropFirst().joined(separator: " ")
            let (speaker, clean) = splitSpeaker(stripTags(raw))
            guard !clean.isEmpty else { continue }
            cues.append(ParsedCue(start: start, end: end, speaker: speaker, text: clean))
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// Remove markup but keep the <v Speaker> name when present.
    private static func stripTags(_ text: String) -> String {
        var working = text
        var speaker = ""
        if let range = working.range(of: "<v\\s+([^>]+)>", options: .regularExpression) {
            speaker = String(working[range].dropFirst(2).dropLast().trimmingCharacters(in: .whitespaces))
        }
        working = working.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return speaker.isEmpty ? working : speaker + ": " + working
    }

    /// Pull "Name: text" apart. Keeps the name short and name-like so a colon in
    /// ordinary speech ("at 9:30 we...") is not mistaken for a speaker.
    static func splitSpeaker(_ text: String) -> (String, String) {
        guard let colon = text.range(of: ": ") else { return ("Speaker", text) }
        let prefix = String(text[..<colon.lowerBound])
        if prefix.count <= 40,
           prefix.range(of: "^[A-Za-z][A-Za-z0-9 .'\\-,()]*$", options: .regularExpression) != nil {
            return (prefix, String(text[colon.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return ("Speaker", text)
    }

    // MARK: - SRT (SubRip)

    static func parseSRT(_ text: String) -> [ParsedCue] {
        let blocks = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n\n")
        var cues: [ParsedCue] = []
        for block in blocks {
            var lines = block.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }
            if Int(lines[0]) != nil && lines.count > 1 { lines.removeFirst() } // index number
            guard let timing = lines.first, timing.contains("-->") else { continue }
            let halves = timing.components(separatedBy: "-->")
            guard halves.count == 2,
                  let start = timestamp(halves[0]),
                  let end = timestamp(halves[1])
            else { continue }
            let raw = lines.dropFirst().joined(separator: " ")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            let (speaker, clean) = splitSpeaker(raw)
            guard !clean.isEmpty else { continue }
            cues.append(ParsedCue(start: start, end: end, speaker: speaker, text: clean))
        }
        return cues.sorted { $0.start < $1.start }
    }

    // MARK: - Teams "live transcript" copy ("Name 0:05" then the spoken line)

    /// Matches a Teams speaker header line and returns (name, seconds).
    static func teamsSpeakerLine(_ line: String) -> (String, Double)? {
        guard let match = line.range(of: "^(.+?)\\s+(\\d{1,2}:\\d{2}(?::\\d{2})?)$", options: .regularExpression) else { return nil }
        let whole = String(line[match])
        guard let space = whole.range(of: "\\s+\\d{1,2}:\\d{2}", options: .regularExpression) else { return nil }
        let name = String(whole[..<space.lowerBound]).trimmingCharacters(in: .whitespaces)
        let time = String(whole[space.lowerBound...]).trimmingCharacters(in: .whitespaces)
        guard name.count >= 2, name.count <= 40,
              name.range(of: "\\d{2,}", options: .regularExpression) == nil,
              let seconds = timestamp(time)
        else { return nil }
        return (name, seconds)
    }

    static func parseTeamsText(_ text: String) -> [ParsedCue] {
        let lines = nonEmptyLines(text)
        var cues: [ParsedCue] = []
        var speaker: String?
        var start: Double = 0
        var buffer: [String] = []
        func flush() {
            guard let name = speaker, !buffer.isEmpty else { return }
            let text = buffer.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { cues.append(ParsedCue(start: start, end: start, speaker: name, text: text)) }
            buffer = []
        }
        for line in lines {
            if let (name, seconds) = teamsSpeakerLine(line) {
                flush()
                speaker = name
                start = seconds
            } else if speaker != nil {
                buffer.append(line)
            }
        }
        flush()
        // Give each cue the next cue's start as its end (last one gets +5s).
        for i in cues.indices {
            cues[i].end = i + 1 < cues.count ? cues[i + 1].start : cues[i].start + 5
        }
        return cues
    }

    // MARK: - Plain text (pasted notes, unknown formats)

    static func parsePlain(_ text: String) -> [ParsedCue] {
        var cues: [ParsedCue] = []
        for block in text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n\n") {
            let clean = block.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            cues.append(ParsedCue(start: 0, end: 0, speaker: "Note", text: clean))
        }
        return cues
    }

    // MARK: - Merge

    /// Merge consecutive same-speaker cues separated by less than 2.5 seconds,
    /// so one thought isn't chopped into ten segments.
    static func merged(_ cues: [ParsedCue]) -> [ParsedCue] {
        var out: [ParsedCue] = []
        var lastEnd: TimeInterval = -999
        for cue in cues.sorted(by: { $0.start < $1.start }) {
            if let last = out.last, last.speaker == cue.speaker, cue.start - lastEnd < 2.5, last.speaker != "Note" {
                out[out.count - 1].text += " " + cue.text
                lastEnd = max(lastEnd, cue.end)
            } else {
                out.append(cue)
                lastEnd = cue.end
            }
        }
        return out
    }
}
