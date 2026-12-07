import Foundation
import CSQLCipher

/// One entry in the People and Companies directory: a canonical name, the calls
/// it appears on, and the raw name variants merged into it.
struct PeopleEntry: Identifiable, Hashable {
    enum Kind: String, Codable, Hashable { case person, company }
    var id: String { name.lowercased() }
    var name: String                 // canonical display name
    var kind: Kind
    var meetingIds: [Int64]          // visible calls mentioning this name
    var aliases: [String]            // raw variants / merged-in names
    var fromCalendarOnly: Bool = false
}

/// An action item line ("- [owner] task") found in a call's summary.
struct PeopleActionItem: Identifiable, Hashable {
    var id: String { "\(meetingId)|\(owner)|\(text)" }
    var meetingId: Int64
    var owner: String
    var text: String
}

/// The user's own "About me" profile. It feeds every summary through
/// PeopleStore.profileGuidance() and the Summarizer guidance hook.
struct PeopleProfile: Codable, Equatable {
    var role = ""
    var company = ""
    var glossary = ""
    var style = "concise"   // concise | detailed | bullets
    var length = "medium"   // short | medium | long
}

enum PeopleStore {
    static let area = "people"

    // MARK: - Merges and renames (duplicate cleanup)

    /// Stored merges as (alias lowercase key, canonical name).
    static func merges() -> [(alias: String, canonical: String)] {
        FeatureKV.list(area, prefix: "merge.").map { (String($0.0.dropFirst("merge.".count)), $0.1) }
    }

    /// The canonical name for `name`, following merge chains (loop-safe).
    static func canonical(_ name: String) -> String {
        var current = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var hops = 0
        while let next = FeatureKV.get(area, "merge." + current.lowercased()), hops < 8 {
            let n = next.trimmingCharacters(in: .whitespacesAndNewlines)
            if n.isEmpty || n.lowercased() == current.lowercased() { break }
            current = n
            hops += 1
        }
        return current
    }

    /// Merge (or rename) `alias` into `canonicalName`: every stored mention of the
    /// alias moves to the canonical name, and future mentions resolve there too.
    static func merge(alias: String, into canonicalName: String) {
        let a = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = canonicalName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !c.isEmpty, a.lowercased() != c.lowercased() else { return }
        FeatureKV.set(area, "merge." + a.lowercased(), c)
        FeatureKV.set(area, "mergeorig." + a.lowercased(), a) // display form for the aliases list
        rewriteEntityName(from: a, to: c, meetingId: nil)
    }

    static func unmerge(alias: String) {
        FeatureKV.delete(area, "merge." + alias.lowercased())
        FeatureKV.delete(area, "mergeorig." + alias.lowercased())
    }

    /// Apply every stored merge to one meeting's extracted entities (called when a
    /// call finishes, so fresh extractions pick up earlier merge decisions).
    static func applyMerges(meetingId: Int64) {
        for (aliasKey, canonicalName) in merges() {
            rewriteEntityName(from: aliasKey, to: canonicalName, meetingId: meetingId)
        }
    }

    /// Rewrite entity rows named `from` (case-insensitive) to `to`. Rows that would
    /// collide with an existing (meeting, kind, name) are dropped afterwards.
    private static func rewriteEntityName(from old: String, to new: String, meetingId: Int64?) {
        let updSQL = meetingId == nil
            ? "UPDATE OR IGNORE entities SET name = ? WHERE LOWER(name) = ?;"
            : "UPDATE OR IGNORE entities SET name = ? WHERE LOWER(name) = ? AND meeting_id = ?;"
        let upd = Database.shared.prepare(updSQL)
        Database.shared.bindText(upd, 1, new)
        Database.shared.bindText(upd, 2, old.lowercased())
        if let meetingId { sqlite3_bind_int64(upd, 3, meetingId) }
        sqlite3_step(upd)
        sqlite3_finalize(upd)
        // Rows skipped by OR IGNORE are duplicates of the canonical row: remove them.
        let delSQL = meetingId == nil
            ? "DELETE FROM entities WHERE LOWER(name) = ?;"
            : "DELETE FROM entities WHERE LOWER(name) = ? AND meeting_id = ?;"
        let del = Database.shared.prepare(delSQL)
        Database.shared.bindText(del, 1, old.lowercased())
        if let meetingId { sqlite3_bind_int64(del, 2, meetingId) }
        sqlite3_step(del)
        sqlite3_finalize(del)
    }

    // MARK: - Calendar attendees (best effort, recorded at launch)

    static func recordAttendees(_ names: [String]) {
        var set = Set(recordedAttendees())
        for n in names {
            let t = n.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.count > 1 { set.insert(t) }
        }
        FeatureKV.set(area, "attendees", set.sorted().prefix(500).joined(separator: "\n"))
    }

    static func recordedAttendees() -> [String] {
        (FeatureKV.get(area, "attendees") ?? "").split(separator: "\n").map(String.init)
    }

    // MARK: - Directory

    /// People and companies seen on visible calls (extracted entities), plus people
    /// seen as calendar attendees. Merges are applied; variants land under one entry.
    static func directory() -> [PeopleEntry] {
        var byKey: [String: PeopleEntry] = [:]
        func add(rawName: String, kind: PeopleEntry.Kind, meetingId: Int64?) {
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count > 1 else { return }
            let canon = canonical(trimmed)
            let key = canon.lowercased()
            if var e = byKey[key] {
                if let m = meetingId, !e.meetingIds.contains(m) { e.meetingIds.append(m) }
                if trimmed != canon && !e.aliases.contains(trimmed) { e.aliases.append(trimmed) }
                if meetingId != nil { e.fromCalendarOnly = false }
                byKey[key] = e
            } else {
                byKey[key] = PeopleEntry(
                    name: canon,
                    kind: kind,
                    meetingIds: meetingId.map { [$0] } ?? [],
                    aliases: trimmed == canon ? [] : [trimmed],
                    fromCalendarOnly: meetingId == nil)
            }
        }
        let stmt = Database.shared.prepare("""
            SELECT e.kind, e.name, e.meeting_id FROM entities e
            JOIN meetings m ON m.id = e.meeting_id
            WHERE m.deleted_at IS NULL ORDER BY e.name;
            """)
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let k = sqlite3_column_text(stmt, 0), let n = sqlite3_column_text(stmt, 1) else { continue }
            let kind: PeopleEntry.Kind = (String(cString: k) == "organization") ? .company : .person
            add(rawName: String(cString: n), kind: kind, meetingId: sqlite3_column_int64(stmt, 2))
        }
        sqlite3_finalize(stmt)
        for name in recordedAttendees() { add(rawName: name, kind: .person, meetingId: nil) }
        // Entity rows are rewritten to the canonical name on merge, so the alias
        // list comes from the stored original spellings.
        for (aliasKey, canonicalName) in merges() {
            let key = canonicalName.lowercased()
            guard var e = byKey[key], let orig = FeatureKV.get(area, "mergeorig." + aliasKey),
                  !e.aliases.contains(orig) else { continue }
            e.aliases.append(orig)
            byKey[key] = e
        }
        return byKey.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - About me profile (feeds every summary)

    static func profile() -> PeopleProfile {
        FeatureKV.getJSON(area, "profile", as: PeopleProfile.self) ?? PeopleProfile()
    }

    static func setProfile(_ p: PeopleProfile) {
        FeatureKV.setJSON(area, "profile", p)
    }

    /// Summary-steering text built from the user's About-me profile. Wired into
    /// Summarizer.guidanceHook by PeopleFeature.start(); "" when the profile is empty.
    static func profileGuidance() -> String {
        guidance(for: profile())
    }

    /// Guidance text for one profile value (shared by the store call and the editor preview).
    static func guidance(for p: PeopleProfile) -> String {
        let role = p.role.trimmingCharacters(in: .whitespacesAndNewlines)
        let company = p.company.trimmingCharacters(in: .whitespacesAndNewlines)
        let glossary = p.glossary.trimmingCharacters(in: .whitespacesAndNewlines)
        let customized = !role.isEmpty || !company.isEmpty || !glossary.isEmpty || p.style != "concise" || p.length != "medium"
        guard customized else { return "" }
        var parts: [String] = []
        var about: [String] = []
        if !role.isEmpty { about.append("the user's role is \(role)") }
        if !company.isEmpty { about.append("the user works at \(company)") }
        if !about.isEmpty {
            parts.append("About the user: " + about.joined(separator: "; ") + ". Use this to tell who is who on the call.")
        }
        if !glossary.isEmpty {
            parts.append("Glossary: spell and use these names and terms exactly: \(glossary).")
        }
        switch p.style {
        case "detailed": parts.append("Write the summary in a thorough, detailed style.")
        case "bullets": parts.append("Write the summary as terse bullet points only.")
        default: parts.append("Write the summary in a concise style.")
        }
        switch p.length {
        case "short": parts.append("Keep it short: at most 4 bullets per section.")
        case "long": parts.append("A longer summary is welcome; do not compress.")
        default: break
        }
        return parts.joined(separator: "\n")
    }

    // MARK: - Per-person detail data

    /// Open action items owned by this entry (or any alias) across its calls' summaries.
    static func actionItems(for entry: PeopleEntry, meetings: [Meeting]) -> [PeopleActionItem] {
        let names = Set(([entry.name] + entry.aliases).map { $0.lowercased() })
        let wanted = Set(entry.meetingIds)
        var out: [PeopleActionItem] = []
        for m in meetings where wanted.contains(m.id) {
            for rawLine in m.summary.components(separatedBy: "\n") {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard line.hasPrefix("-") || line.hasPrefix("•") else { continue }
                guard let open = line.firstIndex(of: "["), let close = line.firstIndex(of: "]"), open < close else { continue }
                let owner = String(line[line.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
                let task = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
                guard !owner.isEmpty, !task.isEmpty else { continue }
                let o = owner.lowercased()
                if names.contains(o) || names.contains(where: { o.contains($0) || $0.contains(o) }) {
                    out.append(PeopleActionItem(meetingId: m.id, owner: owner, text: task))
                }
            }
        }
        return out
    }

    /// Timestamped, speaker-labeled transcript text across this entry's calls, with a
    /// header per call so answers can say which call something came from. Windowed to
    /// fit the on-device model's context.
    static func scopedTranscript(meetingIds: [Int64], cap: Int = 14000) -> String {
        let byId = Dictionary(uniqueKeysWithValues: Database.shared.meetings().map { ($0.id, $0) })
        var entries: [AskTranscript.Entry] = []
        let sorted = meetingIds.compactMap { byId[$0] }.sorted { $0.startedAt < $1.startedAt }
        let day = DateFormatter()
        day.dateStyle = .medium
        day.timeStyle = .short
        for m in sorted {
            entries.append(AskTranscript.Entry(channel: "Call", t: nil, text: "Meeting: \(m.title) (\(day.string(from: m.startedAt)))"))
            for seg in Database.shared.segments(meetingId: m.id) {
                entries.append(AskTranscript.Entry(channel: seg.channel, t: seg.t, text: seg.text))
            }
        }
        return AskTranscript.build(entries: entries, cap: cap)
    }
}
