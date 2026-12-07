import Foundation

// Pure data and formatting for Share: the meeting snapshot, action items, CSV,
// Markdown, and the payloads sent to Slack, a generic webhook and Notion.

struct ShareMeeting {
    var id: Int64
    var title: String
    var appName: String
    var startedAt: Date
    var endedAt: Date?
    var summary: String
    var segments: [ExportSegment]
    var people: [String]
    var orgs: [String]

    var actionItems: [String] { ShareActions.extract(summary) }

    var durationMinutes: Int? {
        guard let e = endedAt else { return nil }
        return max(0, Int(e.timeIntervalSince(startedAt) / 60))
    }

    var exportMeeting: ExportMeeting {
        ExportMeeting(title: title, appName: appName, startedAt: startedAt, endedAt: endedAt, summary: summary, segments: segments)
    }
}

enum ShareFormat {
    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    static func transcriptText(_ m: ShareMeeting) -> String {
        m.segments.map { "[\(NotesExporter.clock($0.t))] \($0.channel): \($0.text)" }.joined(separator: "\n")
    }
}

enum ShareActions {
    /// Open action items from a summary: unchecked checkboxes and bullets under
    /// a heading that mentions "action", "next step" or "to-do".
    static func extract(_ summary: String) -> [String] {
        var items: [String] = []
        var inSection = false
        for raw in summary.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            var body = line
            let isBullet = line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ")
            if isBullet { body = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            if body.hasPrefix("[ ]") {
                let t = String(body.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { items.append(t) }
                continue
            }
            if body.lowercased().hasPrefix("[x]") { continue }
            if isBullet {
                if inSection, !body.isEmpty { items.append(body) }
                continue
            }
            let lower = line.lowercased()
            inSection = lower.contains("action") || lower.contains("next step") || lower.contains("to-do") || lower.contains("todo")
        }
        var seen = Set<String>()
        return items.filter { seen.insert($0.lowercased()).inserted }
    }
}

enum ShareCSV {
    /// One CSV field. Quotes it when needed, and defuses spreadsheet formulas.
    static func field(_ value: String) -> String {
        var v = value
        if let first = v.unicodeScalars.first {
            let risky: Set<Character> = ["=", "+", "@", "\t", "\r"]
            let c = Character(first)
            if risky.contains(c) {
                v = "'" + v
            } else if c == "-", v.count > 1, v[v.index(after: v.startIndex)] != " " {
                v = "'" + v
            }
        }
        let needsQuotes = v.contains(",") || v.contains("\"") || v.contains("\n") || v.contains("\r")
        if needsQuotes { return "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        return v
    }

    static func row(_ fields: [String]) -> String {
        fields.map(field).joined(separator: ",")
    }

    /// One row per call.
    static func meetings(_ list: [ShareMeeting]) -> String {
        var lines = [row(["id", "title", "date", "duration_minutes", "source", "people", "companies", "summary", "action_items"])]
        for m in list {
            lines.append(row([
                String(m.id), m.title, ShareFormat.iso(m.startedAt),
                m.durationMinutes.map(String.init) ?? "", m.appName,
                m.people.joined(separator: "; "), m.orgs.joined(separator: "; "),
                m.summary, m.actionItems.joined(separator: "; "),
            ]))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// One row per transcript line.
    static func transcripts(_ list: [ShareMeeting]) -> String {
        var lines = [row(["meeting_id", "title", "date", "timestamp", "speaker", "text"])]
        for m in list {
            for s in m.segments {
                lines.append(row([String(m.id), m.title, ShareFormat.iso(m.startedAt), NotesExporter.clock(s.t), s.channel, s.text]))
            }
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Minimal reader used by the tests to prove escaping round-trips.
    static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(text.unicodeScalars)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" { field.unicodeScalars.append("\""); i += 1 }
                    else { inQuotes = false }
                } else { field.unicodeScalars.append(c) }
            } else if c == "\"" {
                inQuotes = true
            } else if c == "," {
                row.append(field); field = ""
            } else if c == "\r" {
                // handled with \n
            } else if c == "\n" {
                row.append(field); field = ""
                rows.append(row); row = []
            } else {
                field.unicodeScalars.append(c)
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }
}

enum SharePayloads {

    // MARK: Slack (incoming webhook)

    static func slack(_ m: ShareMeeting) -> [String: Any] {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        var blocks: [[String: Any]] = [
            ["type": "header", "text": ["type": "plain_text", "text": String(m.title.prefix(150))]],
            ["type": "context", "elements": [["type": "mrkdwn", "text": f.string(from: m.startedAt) + (m.durationMinutes.map { " | \($0) min" } ?? "") + (m.people.isEmpty ? "" : " | " + m.people.prefix(6).joined(separator: ", "))]]],
        ]
        let summary = m.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty {
            blocks.append(["type": "section", "text": ["type": "mrkdwn", "text": slackEscape(String(summary.prefix(2800)))]])
        }
        let actions = m.actionItems
        if !actions.isEmpty {
            let text = "*Action items*\n" + actions.prefix(15).map { "• " + slackEscape($0) }.joined(separator: "\n")
            blocks.append(["type": "section", "text": ["type": "mrkdwn", "text": String(text.prefix(2900))]])
        }
        return ["text": "Notes ready: \(m.title)", "blocks": blocks]
    }

    static func slackEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: Generic webhook

    static func webhook(_ m: ShareMeeting, includeTranscript: Bool) -> [String: Any] {
        var meeting: [String: Any] = [
            "id": m.id,
            "title": m.title,
            "source": m.appName,
            "started_at": ShareFormat.iso(m.startedAt),
            "summary": m.summary,
            "people": m.people,
            "companies": m.orgs,
            "action_items": m.actionItems,
        ]
        if let e = m.endedAt { meeting["ended_at"] = ShareFormat.iso(e) }
        if let d = m.durationMinutes { meeting["duration_minutes"] = d }
        if includeTranscript {
            meeting["transcript"] = m.segments.map { ["t": $0.t, "speaker": $0.channel, "text": $0.text] as [String: Any] }
        }
        return ["event": "meeting.finished", "source": "cedarnotes", "meeting": meeting]
    }

    // MARK: Notion (user's own integration token)

    static func chunks(_ text: String, size: Int = 1900) -> [String] {
        var out: [String] = []
        var cur = ""
        for line in text.components(separatedBy: "\n") {
            if line.count > size {
                if !cur.isEmpty { out.append(cur); cur = "" }
                var rest = Substring(line)
                while rest.count > size {
                    out.append(String(rest.prefix(size)))
                    rest = rest.dropFirst(size)
                }
                cur = String(rest)
                continue
            }
            if cur.count + line.count + 1 > size {
                out.append(cur)
                cur = line
            } else {
                cur = cur.isEmpty ? line : cur + "\n" + line
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private static func paragraph(_ text: String) -> [String: Any] {
        ["object": "block", "type": "paragraph", "paragraph": ["rich_text": [["type": "text", "text": ["content": text]]]]]
    }
    private static func heading(_ text: String) -> [String: Any] {
        ["object": "block", "type": "heading_2", "heading_2": ["rich_text": [["type": "text", "text": ["content": text]]]]]
    }
    private static func todo(_ text: String) -> [String: Any] {
        ["object": "block", "type": "to_do", "to_do": ["rich_text": [["type": "text", "text": ["content": String(text.prefix(1900))]]], "checked": false]]
    }

    /// Body for POST https://api.notion.com/v1/pages. `parentIsDatabase` picks
    /// database_id vs page_id; `titleProperty` is the database's title column.
    static func notionPage(_ m: ShareMeeting, parentId: String, parentIsDatabase: Bool, titleProperty: String, includeTranscript: Bool) -> [String: Any] {
        let parent: [String: Any] = parentIsDatabase ? ["database_id": parentId] : ["page_id": parentId]
        let titleValue: [String: Any] = ["title": [["type": "text", "text": ["content": String(m.title.prefix(1900))]]]]
        let properties: [String: Any] = parentIsDatabase ? [titleProperty: titleValue] : ["title": titleValue]
        var children: [[String: Any]] = []
        let summary = m.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty {
            children.append(heading("Summary"))
            for c in chunks(summary) { children.append(paragraph(c)) }
        }
        let actions = m.actionItems
        if !actions.isEmpty {
            children.append(heading("Action items"))
            for a in actions.prefix(30) { children.append(todo(a)) }
        }
        if includeTranscript, !m.segments.isEmpty {
            children.append(heading("Transcript"))
            for c in chunks(ShareFormat.transcriptText(m)) { children.append(paragraph(c)) }
        }
        if children.count > 100 { children = Array(children.prefix(100)) }
        return ["parent": parent, "properties": properties, "children": children]
    }

    static func json(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Webhook URLs must be https (http only for this Mac).
    static func isAllowedWebhookURL(_ s: String) -> Bool {
        guard let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), let host = u.host?.lowercased(), let scheme = u.scheme?.lowercased() else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && (host == "localhost" || host == "127.0.0.1")
    }
}
