import Foundation

enum DictationStyle: String, CaseIterable, Identifiable {
    case casual, formal, bullets
    var id: String { rawValue }
    var title: String {
        switch self {
        case .casual: return "Casual"
        case .formal: return "Formal"
        case .bullets: return "Bullets"
        }
    }
}

/// Rule-based cleanup of dictated text. No model, no network.
enum VoiceTypingCleanup {
    // MARK: regex helper
    private static func replace(_ s: String, pattern: String, with template: String, options: NSRegularExpression.Options = [.caseInsensitive]) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return s }
        let range = NSRange(s.startIndex..., in: s)
        return re.stringByReplacingMatches(in: s, options: [], range: range, withTemplate: template)
    }

    // MARK: personal dictionary

    struct Entry: Equatable { let from: String; let to: String }

    /// Parses lines like `cedar notes => CedarNotes` or `teh=the`. Blank lines and `#` comments are skipped.
    static func parseDictionary(_ text: String) -> [Entry] {
        var out: [Entry] = []
        for raw in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts: [String]
            if line.contains("=>") { parts = line.components(separatedBy: "=>") }
            else { parts = line.components(separatedBy: "=") }
            guard parts.count >= 2 else { continue }
            let from = parts[0].trimmingCharacters(in: .whitespaces)
            let to = parts.dropFirst().joined(separator: "=").trimmingCharacters(in: .whitespaces)
            if from.isEmpty { continue }
            out.append(Entry(from: from, to: to))
        }
        return out
    }

    /// Whole-word, case-insensitive replacement.
    static func applyDictionary(_ text: String, entries: [Entry]) -> String {
        var s = text
        for e in entries {
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: e.from) + "(?![\\p{L}\\p{N}])"
            s = replace(s, pattern: pattern, with: NSRegularExpression.escapedTemplate(for: e.to))
        }
        return s
    }

    // MARK: cleanup steps

    static let fillers = ["um", "umm", "uh", "uhh", "er", "erm", "ah", "hmm", "you know", "i mean", "sort of like"]

    static func removeFillers(_ text: String) -> String {
        var s = text
        for f in fillers {
            let p = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: f) + "(?![\\p{L}\\p{N}])[,]?\\s*"
            s = replace(s, pattern: p, with: "")
        }
        return collapseSpaces(s)
    }

    static func collapseSpaces(_ text: String) -> String {
        var s = replace(text, pattern: "[ \\t]+", with: " ")
        s = replace(s, pattern: " +([,.!?;:])", with: "$1")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "comma", "period", "question mark", "new line" spoken as commands.
    static func spokenPunctuation(_ text: String) -> String {
        var s = text
        let rules: [(String, String)] = [
            ("\\s*(?<![\\p{L}])new paragraph(?![\\p{L}])[.,]?\\s*", "\n\n"),
            ("\\s*(?<![\\p{L}])new line(?![\\p{L}])[.,]?\\s*", "\n"),
            ("\\s*(?<![\\p{L}])question mark(?![\\p{L}])", "?"),
            ("\\s*(?<![\\p{L}])exclamation (?:mark|point)(?![\\p{L}])", "!"),
            ("\\s*(?<![\\p{L}])full stop(?![\\p{L}])", "."),
            ("\\s*(?<![\\p{L}])comma(?![\\p{L}])", ","),
        ]
        for (p, r) in rules { s = replace(s, pattern: p, with: r) }
        return s
    }

    static func fixPronounI(_ text: String) -> String {
        var s = replace(text, pattern: "(?<![\\p{L}\\p{N}'])i(?![\\p{L}\\p{N}])(?=[\\s,.!?;:]|$)", with: "I")
        s = replace(s, pattern: "(?<![\\p{L}\\p{N}])i'(m|ll|ve|d)(?![\\p{L}])", with: "I'$1")
        return s
    }

    /// Capitalize the first letter of the text and after . ! ? and newlines.
    static func capitalizeSentences(_ text: String) -> String {
        var out = ""
        var capNext = true
        for ch in text {
            if capNext, ch.isLetter {
                out.append(contentsOf: String(ch).uppercased())
                capNext = false
            } else {
                out.append(ch)
                if ch == "." || ch == "!" || ch == "?" || ch == "\n" { capNext = true }
                else if !ch.isWhitespace && ch != "-" && ch != "\"" && ch != "(" { capNext = false }
            }
        }
        return out
    }

    static func ensureEndPunctuation(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last else { return t }
        if ".!?".contains(last) { return t }
        return t + "."
    }

    static let contractions: [(String, String)] = [
        ("can't", "cannot"), ("won't", "will not"), ("don't", "do not"), ("doesn't", "does not"),
        ("didn't", "did not"), ("isn't", "is not"), ("aren't", "are not"), ("wasn't", "was not"),
        ("weren't", "were not"), ("haven't", "have not"), ("hasn't", "has not"), ("shouldn't", "should not"),
        ("wouldn't", "would not"), ("couldn't", "could not"), ("it's", "it is"), ("that's", "that is"),
        ("i'm", "I am"), ("i've", "I have"), ("i'll", "I will"), ("we're", "we are"), ("they're", "they are"),
        ("gonna", "going to"), ("wanna", "want to"), ("gotta", "have to"),
    ]

    static func expandContractions(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "\u{2019}", with: "'")
        for (a, b) in contractions {
            let p = "(?<![\\p{L}\\p{N}'])" + NSRegularExpression.escapedPattern(for: a) + "(?![\\p{L}\\p{N}'])"
            s = replace(s, pattern: p, with: NSRegularExpression.escapedTemplate(for: b))
        }
        return s
    }

    /// Splits into sentences on . ! ? and newlines.
    static func sentences(_ text: String) -> [String] {
        var parts: [String] = []
        var cur = ""
        for ch in text {
            if ch == "\n" {
                if !cur.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(cur) }
                cur = ""
            } else {
                cur.append(ch)
                if ch == "." || ch == "!" || ch == "?" {
                    parts.append(cur); cur = ""
                }
            }
        }
        if !cur.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(cur) }
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: main entry

    static func clean(_ raw: String, style: DictationStyle, dictionary: [Entry] = []) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        s = spokenPunctuation(s)
        s = removeFillers(s)
        s = applyDictionary(s, entries: dictionary)
        s = fixPronounI(s)
        switch style {
        case .casual:
            s = capitalizeSentences(s)
            // Short single phrases read better without a forced period.
            let words = s.split(separator: " ").count
            if words > 6 { s = ensureEndPunctuation(s) }
        case .formal:
            s = expandContractions(s)
            s = fixPronounI(s)
            s = capitalizeSentences(s)
            s = ensureEndPunctuation(s)
        case .bullets:
            let items = sentences(s).map { sentence -> String in
                var t = sentence
                while let l = t.last, ".!".contains(l) { t.removeLast() }
                t = t.trimmingCharacters(in: .whitespaces)
                return capitalizeSentences(t)
            }.filter { !$0.isEmpty }
            s = items.map { "- " + $0 }.joined(separator: "\n")
        }
        // Dictionary replacements are re-applied last so casing the user typed wins.
        if style != .bullets { s = applyDictionary(s, entries: dictionary) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
