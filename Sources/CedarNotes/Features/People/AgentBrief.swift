import Foundation

/// "My context": a plain-text brief of who the user is and what they work on,
/// built on this Mac from their own calls. No model, nothing leaves the machine.
/// It is served to other AI tools through the local MCP tool get_agent_brief.
enum AgentBrief {
    static let stop: Set<String> = ["the", "and", "that", "this", "with", "for", "from", "about", "have", "will", "they", "their", "there", "would", "could", "should", "what", "when", "then", "than", "were", "been", "just", "like", "also", "into", "over", "more", "some", "going", "need", "want", "call", "meeting", "summary", "action", "items", "discussed", "decision", "decisions", "next", "steps", "topics", "notes"]

    static func top(_ values: [String], limit: Int, minCount: Int = 1) -> [(String, Int)] {
        var counts: [String: Int] = [:]
        for v in values { let k = v.trimmingCharacters(in: .whitespacesAndNewlines); if !k.isEmpty { counts[k, default: 0] += 1 } }
        return counts.filter { $0.value >= minCount }.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map { ($0.key, $0.value) }
    }

    static func topics(_ meetings: [ShareMeeting], limit: Int) -> [(String, Int)] {
        var counts: [String: Int] = [:]
        for m in meetings {
            var seen = Set<String>()
            let words = (m.title + " " + m.summary).lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            for w in words where w.count >= 5 && !stop.contains(w) && seen.insert(w).inserted { counts[w, default: 0] += 1 }
        }
        return counts.filter { $0.value >= 2 }.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map { ($0.key, $0.value) }
    }

    static func build(meetings: [ShareMeeting], profile: PeopleProfile) -> String {
        var out = ["# My context", ""]
        var about: [String] = []
        if !profile.role.isEmpty { about.append("Role: \(profile.role)") }
        if !profile.company.isEmpty { about.append("Company: \(profile.company)") }
        if !profile.glossary.isEmpty { about.append("Terms and names to spell exactly: \(profile.glossary)") }
        if !about.isEmpty { out += ["## About me"] + about.map { "- " + $0 } + [""] }
        guard meetings.count >= 3 else {
            out.append("Not enough calls yet to build a picture (needs at least 3, has \(meetings.count)).")
            return out.joined(separator: "\n")
        }
        let people = top(meetings.flatMap { $0.people }, limit: 10)
        if !people.isEmpty { out += ["## Key relationships"] + people.map { "- \($0.0) (\($0.1) calls)" } + [""] }
        let orgs = top(meetings.flatMap { $0.orgs }, limit: 8)
        if !orgs.isEmpty { out += ["## Companies"] + orgs.map { "- \($0.0) (\($0.1) calls)" } + [""] }
        let tp = topics(meetings, limit: 10)
        if !tp.isEmpty { out += ["## Recurring topics and projects"] + tp.map { "- \($0.0) (in \($0.1) calls)" } + [""] }
        let open = meetings.prefix(5).flatMap { $0.actionItems }.prefix(8)
        if !open.isEmpty { out += ["## Recent action items"] + open.map { "- " + $0 } + [""] }
        let cal = Calendar.current
        let hours = top(meetings.map { String(cal.component(.hour, from: $0.startedAt)) }, limit: 2)
        if !hours.isEmpty { out += ["## Habits", "- Most calls start around " + hours.map { "\($0.0):00" }.joined(separator: " and "), "- \(meetings.count) calls recorded"] }
        return out.joined(separator: "\n")
    }
}
