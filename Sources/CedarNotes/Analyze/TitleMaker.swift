import Foundation
import NaturalLanguage

/// Smart titles for calls that have no calendar event: the main topics people
/// actually talked about, found on-device. Calendar-sourced titles are never replaced.
enum TitleMaker {
    /// Titles the app generated itself ("Zoom call, Dec 7, 2026 at 8:33 AM", "Meeting ...").
    static func isGeneric(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return true }
        return t.contains(" call, ") || t.hasPrefix("Meeting ") || t.lowercased() == "manual call"
    }

    private static let stop: Set<String> = [
        "thing","things","time","way","lot","bit","kind","sort","guy","people","day","week","year","today","yeah","okay","stuff",
        "question","something","anything","everything","one","two","three","point","part","case","idea","kinda","gonna","wanna",
        "morning","afternoon","minute","minutes","hour","hours","call","meeting","others","speaker","right","sense","mean","need",
    ]

    /// Top topic words, most frequent first. Speaker labels are ignored.
    static func topics(transcript: String, limit: Int = 3) -> [String] {
        var body = ""
        for lineSub in transcript.split(separator: "\n") {
            var line = String(lineSub)
            if line.hasPrefix("["), let c = line.firstIndex(of: "]") { line = String(line[line.index(after: c)...]).trimmingCharacters(in: .whitespaces) }
            if let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) <= 30 {
                line = String(line[line.index(after: colon)...])
            }
            body += line + "\n"
        }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = body
        var counts: [String: Int] = [:]
        var display: [String: String] = [:]
        tagger.enumerateTags(in: body.startIndex..<body.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, r in
            guard tag == .noun || tag == .otherWord else { return true }
            let w = String(body[r])
            let key = w.lowercased()
            guard key.count >= 4, !stop.contains(key), key.allSatisfy({ $0.isLetter || $0 == " " || $0 == "-" }) else { return true }
            counts[key, default: 0] += 1
            if display[key] == nil { display[key] = w }
            return true
        }
        let ranked = counts.filter { $0.value >= 2 }.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        return ranked.prefix(limit).map { k, _ in
            let w = display[k] ?? k
            return w.first?.isUppercase == true ? w : w.capitalized
        }
    }

    /// "Budget, Hiring & Roadmap (Zoom, Dec 7)" or, with invitees, "With Sam: Budget & Hiring (Dec 7)".
    static func make(transcript: String, appName: String, date: Date, attendees: [String] = []) -> String? {
        let t = topics(transcript: transcript)
        guard !t.isEmpty else { return nil }
        let topic: String
        switch t.count {
        case 1: topic = t[0]
        case 2: topic = "\(t[0]) & \(t[1])"
        default: topic = "\(t[0]), \(t[1]) & \(t[2])"
        }
        let df = DateFormatter(); df.dateFormat = "MMM d"
        let day = df.string(from: date)
        let app = ["Zoom", "Google Meet", "Meet", "Teams", "Microsoft Teams", "Webex", "Slack", "FaceTime"].contains(appName) ? appName : ""
        let tail = app.isEmpty ? day : "\(app), \(day)"
        if !attendees.isEmpty, attendees.count <= 2 {
            return "With \(attendees.joined(separator: " & ")): \(topic) (\(tail))"
        }
        return "\(topic) (\(tail))"
    }
}
