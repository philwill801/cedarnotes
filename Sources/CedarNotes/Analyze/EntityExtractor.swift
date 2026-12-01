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
        let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .joinNames]
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: options) { tag, range in
            guard let tag else { return true }
            let name = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.count > 1 else { return true }
            switch tag {
            case .personalName:
                if !people.contains(name) { people.append(name) }
            case .organizationName:
                if !organizations.contains(name) { organizations.append(name) }
            default:
                break
            }
            return true
        }
        return MeetingEntities(people: people, organizations: organizations)
    }

    /// Extract from a meeting's title + transcript and store the result.
    static func refresh(meetingId: Int64, title: String) {
        let transcript = Database.shared.transcript(meetingId: meetingId)
        let found = extract(from: title + "\n" + transcript)
        Database.shared.setEntities(meetingId: meetingId, people: found.people, organizations: found.organizations)
    }
}
