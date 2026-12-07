import Foundation

// Pure logic for Prep: unified events, briefs, action items, follow-up drafts,
// notification planning. No database or UI access, so it is testable headless.

struct UnifiedEvent: Identifiable, Equatable {
    var id: String
    var source: String // "Google", "Calendar", "ICS"
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
    var joinURL: URL?
    var attendees: [PrepPerson]
    var notes: String
    var location: String
    var accountId: String = ""
}

struct PrepPastMeeting {
    var id: Int64
    var title: String
    var date: Date
    var people: [String]
    var orgs: [String]
    var summary: String
}

struct PrepActionItem: Equatable {
    var text: String
    var meetingTitle: String
    var date: Date
}

struct PrepBrief {
    var related: [(title: String, date: Date, why: String)]
    var actionItems: [PrepActionItem]
    var agenda: [String]
    var attendeeLine: String

    var isEmpty: Bool { related.isEmpty && actionItems.isEmpty && agenda.isEmpty }
}

struct PlannedNotification: Equatable {
    var id: String
    var fireDate: Date
    var title: String
    var body: String
}

enum PrepLogic {

    // MARK: - Merge

    static func titleKey(_ e: UnifiedEvent) -> String {
        PrepText.normalize(e.title) + "@" + String(Int(e.start.timeIntervalSince1970 / 60))
    }

    /// Merge lists from several sources. Duplicates (same title and start minute)
    /// keep the richer entry (join link, attendees with emails).
    static func merge(_ lists: [[UnifiedEvent]]) -> [UnifiedEvent] {
        var byKey: [String: UnifiedEvent] = [:]
        var order: [String] = []
        for list in lists {
            for e in list {
                let k = titleKey(e)
                if var existing = byKey[k] {
                    if existing.joinURL == nil { existing.joinURL = e.joinURL }
                    let existingEmails = existing.attendees.filter { !$0.email.isEmpty }.count
                    let newEmails = e.attendees.filter { !$0.email.isEmpty }.count
                    if newEmails > existingEmails || (existing.attendees.isEmpty && !e.attendees.isEmpty) {
                        existing.attendees = e.attendees
                    }
                    if existing.notes.isEmpty { existing.notes = e.notes }
                    if existing.location.isEmpty { existing.location = e.location }
                    byKey[k] = existing
                } else {
                    byKey[k] = e
                    order.append(k)
                }
            }
        }
        return order.compactMap { byKey[$0] }.sorted { $0.start < $1.start }
    }

    // MARK: - Action items

    /// Open action items from a summary: unchecked checkboxes, plus bullets
    /// under a heading that mentions "action" or "next steps".
    static func actionItems(in summary: String) -> [String] {
        var items: [String] = []
        var inSection = false
        for rawLine in summary.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let lower = line.lowercased()
            if let box = checkbox(line) {
                if !box.done, !box.text.isEmpty { items.append(box.text) }
                continue
            }
            let isBullet = isBulletLine(line)
            if !isBullet {
                // A heading-like line starts or ends a section.
                let looksLikeHeading = line.hasPrefix("#") || line.hasSuffix(":") || (line.hasPrefix("**") && line.hasSuffix("**"))
                if looksLikeHeading || line.count < 40 {
                    inSection = lower.contains("action") || lower.contains("next step") || lower.contains("to-do") || lower.contains("todo")
                }
                continue
            }
            if inSection {
                let text = stripBullet(line)
                if !text.isEmpty { items.append(text) }
            }
        }
        var seen = Set<String>()
        return items.filter { seen.insert($0.lowercased()).inserted }
    }

    static func isBulletLine(_ line: String) -> Bool {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") { return true }
        if let dot = line.firstIndex(of: "."), line[line.startIndex..<dot].allSatisfy({ $0.isNumber }), !line[line.startIndex..<dot].isEmpty {
            return true
        }
        return false
    }

    static func stripBullet(_ line: String) -> String {
        var s = line
        if s.hasPrefix("- ") || s.hasPrefix("* ") || s.hasPrefix("• ") {
            s = String(s.dropFirst(2))
        } else if let dot = s.firstIndex(of: "."), !s[s.startIndex..<dot].isEmpty, s[s.startIndex..<dot].allSatisfy({ $0.isNumber }) {
            s = String(s[s.index(after: dot)...])
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    static func checkbox(_ line: String) -> (done: Bool, text: String)? {
        var s = line
        if s.hasPrefix("- ") || s.hasPrefix("* ") { s = String(s.dropFirst(2)) }
        s = s.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("[ ]") { return (false, String(s.dropFirst(3)).trimmingCharacters(in: .whitespaces)) }
        if s.lowercased().hasPrefix("[x]") { return (true, String(s.dropFirst(3)).trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    // MARK: - Brief

    /// Strips digits and dates so "Weekly sync 12/7" and "Weekly sync 12/14" match.
    static func seriesKey(_ title: String) -> String {
        var kept = ""
        for ch in title where !ch.isNumber { kept.append(ch) }
        return PrepText.normalize(kept)
    }

    static func emailDomainLabel(_ email: String) -> String {
        guard let at = email.firstIndex(of: "@") else { return "" }
        let domain = String(email[email.index(after: at)...])
        let parts = domain.split(separator: ".")
        if parts.count >= 2 { return PrepText.normalize(String(parts[parts.count - 2])) }
        return PrepText.normalize(domain)
    }

    static let freeMailLabels: Set<String> = ["gmail", "yahoo", "outlook", "hotmail", "icloud", "me", "aol", "proton", "protonmail", "live", "msn"]

    static func buildBrief(event: UnifiedEvent, past: [PrepPastMeeting], now: Date, maxRelated: Int = 5) -> PrepBrief {
        let attendeeNames = Set(event.attendees.map { PrepText.normalize($0.name) }.filter { !$0.isEmpty })
        let domainLabels = Set(event.attendees.map { emailDomainLabel($0.email) }.filter { !$0.isEmpty && !freeMailLabels.contains($0) })
        let titleNorm = PrepText.normalize(event.title)
        let evSeries = seriesKey(event.title)

        struct Scored { var m: PrepPastMeeting; var score: Int; var why: [String] }
        var scored: [Scored] = []
        for m in past where m.date < now {
            var score = 0
            var why: [String] = []
            if !evSeries.isEmpty, seriesKey(m.title) == evSeries {
                score += 3
                why.append("same meeting series")
            }
            let shared = m.people.filter { attendeeNames.contains(PrepText.normalize($0)) }
            if !shared.isEmpty {
                score += 2 * shared.count
                why.append("with " + shared.prefix(3).joined(separator: ", "))
            }
            var orgHit: String? = nil
            for org in m.orgs {
                let o = PrepText.normalize(org)
                if o.isEmpty { continue }
                if domainLabels.contains(o) || (o.count >= 4 && titleNorm.contains(o)) { orgHit = org; break }
            }
            if let org = orgHit {
                score += 2
                why.append(org)
            }
            if score > 0 { scored.append(Scored(m: m, score: score, why: why)) }
        }
        scored.sort { a, b in a.score != b.score ? a.score > b.score : a.m.date > b.m.date }
        let top = Array(scored.prefix(maxRelated))
        var actions: [PrepActionItem] = []
        for s in top {
            for text in actionItems(in: s.m.summary) {
                actions.append(PrepActionItem(text: text, meetingTitle: s.m.title, date: s.m.date))
            }
        }
        let agenda = agendaLines(event.notes)
        let names = event.attendees.map { $0.name }.filter { !$0.isEmpty }
        let line = names.isEmpty ? "" : names.prefix(8).joined(separator: ", ") + (names.count > 8 ? " and \(names.count - 8) more" : "")
        return PrepBrief(
            related: top.map { (title: $0.m.title, date: $0.m.date, why: $0.why.joined(separator: ", ")) },
            actionItems: actions,
            agenda: agenda,
            attendeeLine: line
        )
    }

    /// Agenda from the event description: non-empty lines, links and dial-in
    /// boilerplate removed, capped.
    static func agendaLines(_ notes: String) -> [String] {
        var out: [String] = []
        for raw in notes.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let lower = line.lowercased()
            if lower.contains("http://") || lower.contains("https://") { continue }
            if lower.hasPrefix("join ") || lower.contains("meeting id") || lower.contains("passcode") || lower.contains("dial") || lower.contains("one tap mobile") { continue }
            out.append(line.count > 200 ? String(line.prefix(200)) + "..." : line)
            if out.count >= 12 { break }
        }
        return out
    }

    static func briefText(event: UnifiedEvent, brief: PrepBrief) -> String {
        var lines: [String] = []
        lines.append("Prep: \(event.title)")
        if !brief.attendeeLine.isEmpty { lines.append("With: \(brief.attendeeLine)") }
        if !brief.agenda.isEmpty {
            lines.append("")
            lines.append("Agenda from the invite")
            for a in brief.agenda { lines.append("- " + a) }
        }
        if !brief.related.isEmpty {
            lines.append("")
            lines.append("Earlier calls")
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .none
            for r in brief.related {
                lines.append("- \(r.title) (\(f.string(from: r.date)))" + (r.why.isEmpty ? "" : ", " + r.why))
            }
        }
        if !brief.actionItems.isEmpty {
            lines.append("")
            lines.append("Open action items")
            for a in brief.actionItems { lines.append("- \(a.text) (from \(a.meetingTitle))") }
        }
        if brief.isEmpty {
            lines.append("")
            lines.append("No earlier calls with these people or this company yet.")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Follow-up email

    static func domain(of email: String) -> String {
        guard let at = email.firstIndex(of: "@") else { return "" }
        return String(email[email.index(after: at)...]).lowercased()
    }

    /// Guests with an email whose domain is not one of `myDomains`. With no
    /// domains configured every guest with an email counts as outside.
    static func outsideGuests(_ attendees: [PrepPerson], myDomains: [String]) -> [PrepPerson] {
        let mine = Set(myDomains.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        return attendees.filter { !$0.email.isEmpty && !mine.contains(domain(of: $0.email)) }
    }

    struct FollowUp: Equatable {
        var to: [String]
        var subject: String
        var body: String
    }

    static func followUpDraft(meetingTitle: String, date: Date, guests: [PrepPerson], allAttendees: [PrepPerson],
                              summary: String, myName: String) -> FollowUp {
        let firsts = guests.map { $0.name.split(separator: " ").first.map(String.init) ?? $0.name }.filter { !$0.isEmpty }
        let greeting: String
        if firsts.isEmpty { greeting = "Hi all," }
        else if firsts.count == 1 { greeting = "Hi \(firsts[0])," }
        else { greeting = "Hi " + firsts.dropLast().joined(separator: ", ") + " and " + firsts[firsts.count - 1] + "," }
        let f = DateFormatter()
        f.dateStyle = .long
        f.timeStyle = .none
        var lines: [String] = [greeting, "", "Thanks for the time on \(f.string(from: date)). Here is a quick recap of \(meetingTitle)."]
        let recap = summaryHighlights(summary, max: 8)
        if !recap.isEmpty {
            lines.append("")
            lines.append("Recap")
            for r in recap { lines.append("- " + r) }
        }
        let actions = actionItems(in: summary)
        if !actions.isEmpty {
            lines.append("")
            lines.append("Action items")
            for a in actions.prefix(12) { lines.append("- " + a) }
        }
        lines.append("")
        lines.append("Let me know if I missed anything.")
        lines.append("")
        lines.append(myName.isEmpty ? "Thanks" : "Thanks,\n\(myName)")
        _ = allAttendees
        return FollowUp(to: guests.map { $0.email }, subject: "Follow-up: \(meetingTitle)", body: lines.joined(separator: "\n"))
    }

    /// Up to `max` bullet or sentence lines from the summary body, skipping the
    /// action-item section (it is listed separately).
    static func summaryHighlights(_ summary: String, max: Int) -> [String] {
        var out: [String] = []
        var skipping = false
        for raw in summary.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if checkbox(line) != nil { continue }
            if isBulletLine(line) {
                if skipping { continue }
                let t = stripBullet(line)
                if !t.isEmpty { out.append(t) }
            } else {
                let lower = line.lowercased()
                let heading = line.hasPrefix("#") || line.hasSuffix(":") || (line.hasPrefix("**") && line.hasSuffix("**")) || line.count < 40
                if heading {
                    skipping = lower.contains("action") || lower.contains("next step") || lower.contains("to-do") || lower.contains("todo")
                } else if !skipping {
                    out.append(line)
                }
            }
            if out.count >= max { break }
        }
        return out
    }

    static func mailtoURL(to: [String], subject: String, body: String) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        let recipients = to.map { enc($0).replacingOccurrences(of: "%40", with: "@") }.joined(separator: ",")
        let cappedBody = body.count > 1800 ? String(body.prefix(1800)) + "..." : body
        return URL(string: "mailto:\(recipients)?subject=\(enc(subject))&body=\(enc(cappedBody))")
    }

    // MARK: - Notifications

    /// "Starting soon" notifications for timed events whose fire time is still
    /// ahead, soonest first, capped.
    static func planStartingSoon(events: [UnifiedEvent], now: Date, leadMinutes: Int, horizon: TimeInterval = 7 * 86400, cap: Int = 40) -> [PlannedNotification] {
        var out: [PlannedNotification] = []
        for e in events.sorted(by: { $0.start < $1.start }) {
            if e.allDay { continue }
            if e.start > now.addingTimeInterval(horizon) { continue }
            let fire = e.start.addingTimeInterval(-Double(leadMinutes) * 60)
            if fire <= now { continue }
            let body = leadMinutes == 1 ? "Starts in 1 minute." : "Starts in \(leadMinutes) minutes."
            out.append(PlannedNotification(id: "cedar.prep.soon." + titleKey(e), fireDate: fire, title: e.title, body: body + (e.joinURL != nil ? " Open CedarNotes to join and record." : "")))
            if out.count >= cap { break }
        }
        return out
    }

    // MARK: - ICS to unified

    static func unified(from occurrences: [ICSOccurrence], source: String) -> [UnifiedEvent] {
        occurrences.map { o in
            UnifiedEvent(
                id: "ics:" + o.uid + ":" + String(Int(o.start.timeIntervalSince1970)),
                source: source,
                title: o.title,
                start: o.start,
                end: o.end,
                allDay: o.allDay,
                joinURL: PrepText.joinURL(in: o.location + " " + o.notes),
                attendees: o.attendees,
                notes: o.notes,
                location: o.location
            )
        }
    }

    /// Encode attendees for the prep_links table.
    static func encodePeople(_ people: [PrepPerson]) -> String {
        people.map { $0.name.replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: "\n", with: " ") + "|" + $0.email }.joined(separator: "\n")
    }

    static func decodePeople(_ s: String) -> [PrepPerson] {
        s.components(separatedBy: "\n").compactMap { line in
            let parts = line.components(separatedBy: "|")
            guard parts.count == 2, !(parts[0].isEmpty && parts[1].isEmpty) else { return nil }
            return PrepPerson(name: parts[0], email: parts[1])
        }
    }
}
