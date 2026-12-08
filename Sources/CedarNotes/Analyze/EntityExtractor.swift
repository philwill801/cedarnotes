import Foundation
import NaturalLanguage

/// People and companies mentioned in a meeting, extracted fully on-device with
/// Apple's NaturalLanguage framework. No network, no account, no subscription.
struct MeetingEntities: Equatable {
    var people: [String]
    var organizations: [String]
}

enum EntityExtractor {
    /// Find personal and organization names in meeting text (title + transcript).
    static func extract(from text: String) -> MeetingEntities {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        // Pin the language: name-type tagging varies with the ambient locale,
        // and the app's notes are English. Determinism beats auto-detection.
        tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)
        var people: [String] = []
        var organizations: [String] = []
        var counts: [String: Int] = [:]
        let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .joinNames]
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: options) { tag, range in
            guard let tag else { return true }
            let name = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.count > 1 else { return true }
            switch tag {
            case .personalName:
                counts["p:" + name, default: 0] += 1
                if !people.contains(name) { people.append(name) }
            case .organizationName:
                counts["o:" + name, default: 0] += 1
                if !organizations.contains(name) { organizations.append(name) }
            default:
                break
            }
            return true
        }
        return MeetingEntities(people: cleanPeople(people, counts: counts),
                               organizations: cleanOrgs(organizations, counts: counts))
    }

    // MARK: - Filtering (speech transcripts are full of false positives)

    static let notNames: Set<String> = [
        "um", "uh", "umm", "uhh", "hmm", "yeah", "yep", "yes", "okay", "ok", "sorry", "thanks", "thank",
        "hey", "hello", "hi", "so", "well", "like", "right", "sure", "cool", "great", "good", "bye",
        "christmas", "easter", "thanksgiving", "halloween", "jesus", "christ", "god", "lord",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "may", "june", "july", "august", "september",
        "october", "november", "december", "mom", "dad", "man", "dude", "guys", "folks", "sir", "ma'am",
        "mr", "mrs", "ms", "dr", "zoom", "google", "meet", "teams", "siri", "alexa", "ai",
        "america", "american", "utah", "gosh", "dang", "wow", "oh", "ah", "anyway", "actually"
    ]
    static let greetings: Set<String> = ["hey", "hi", "hello", "thanks", "thank", "ok", "okay", "so", "and", "um", "uh", "yeah", "sorry", "dear"]

    static func cleanPeople(_ raw: [String], counts: [String: Int]) -> [String] {
        var cleaned: [(name: String, count: Int)] = []
        for r in raw {
            var words = r.split(separator: " ").map(String.init)
            // "Hey Jamie" -> "Jamie"
            while let f = words.first, greetings.contains(f.lowercased()) { words.removeFirst() }
            guard !words.isEmpty else { continue }
            let name = words.joined(separator: " ")
            let n = counts["p:" + r] ?? 1
            // Must look like a name: starts uppercase, letters only, 3+ characters.
            guard let first = name.first, first.isUppercase, name.count >= 3,
                  name.allSatisfy({ $0.isLetter || $0 == " " || $0 == "'" || $0 == "-" || $0 == "." }) else { continue }
            if words.allSatisfy({ notNames.contains($0.lowercased()) }) { continue }
            if words.count == 1 && notNames.contains(name.lowercased()) { continue }
            // A lone first name needs to be said more than once to count.
            if words.count == 1 && n < 2 { continue }
            if let i = cleaned.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
                cleaned[i].count += n
            } else {
                cleaned.append((name, n))
            }
        }
        // Drop "Phil" when "Phil Williams" is already listed.
        let fulls = cleaned.filter { $0.name.contains(" ") }.map { $0.name.lowercased() }
        let out = cleaned.filter { c in
            c.name.contains(" ") || !fulls.contains(where: { $0.hasPrefix(c.name.lowercased() + " ") || $0.hasSuffix(" " + c.name.lowercased()) })
        }
        return out.map(\.name)
    }

    static let notOrgs: Set<String> = [
        "hvac", "iso", "ip", "sas", "ai", "api", "ceo", "cfo", "cto", "pdf", "usa", "us", "uk", "tv", "pr", "hr", "it",
        "zoom", "google meet", "teams", "microsoft teams", "okay", "um", "uh", "sachs"
    ]

    static func cleanOrgs(_ raw: [String], counts: [String: Int]) -> [String] {
        var out: [String] = []
        for r in raw {
            let name = r.trimmingCharacters(in: .whitespaces)
            let n = counts["o:" + r] ?? 1
            guard let first = name.first, first.isUppercase, name.count >= 4 || name.contains(" ") else { continue }
            if notOrgs.contains(name.lowercased()) { continue }
            let words = name.split(separator: " ")
            // Bare acronyms (ISO, HVAC, IP) are almost never company names in a transcript.
            if words.count == 1 && name == name.uppercased() { continue }
            if words.count == 1 && n < 2 { continue }
            if !out.contains(where: { $0.lowercased() == name.lowercased() }) { out.append(name) }
        }
        return out
    }

    /// Extract from a meeting's title + transcript and store the result.
    static func refresh(meetingId: Int64, title: String) {
        let transcript = Database.shared.transcript(meetingId: meetingId)
        let found = extract(from: title + "\n" + transcript)
        Database.shared.setEntities(meetingId: meetingId, people: found.people, organizations: found.organizations)
    }
}
