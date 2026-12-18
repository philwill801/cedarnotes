import Foundation

struct LibraryFolder: Codable, Identifiable, Hashable {
    var id: String
    var name: String
}

enum LibraryStore {
    static let area = "library"
    static let pinnedId = "pinned"

    // MARK: folders
    static func folders() -> [LibraryFolder] {
        FeatureKV.list(area, prefix: "folder.").compactMap { try? JSONDecoder().decode(LibraryFolder.self, from: Data($0.1.utf8)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
    @discardableResult
    static func createFolder(name: String) -> LibraryFolder {
        let f = LibraryFolder(id: "f-" + UUID().uuidString.prefix(8).lowercased(), name: name)
        FeatureKV.setJSON(area, "folder." + f.id, f)
        return f
    }
    static func renameFolder(id: String, to name: String) {
        guard var f = FeatureKV.getJSON(area, "folder." + id, as: LibraryFolder.self) else { return }
        f.name = name
        FeatureKV.setJSON(area, "folder." + id, f)
    }
    static func deleteFolder(id: String) {
        FeatureKV.delete(area, "folder." + id)
        FeatureKV.delete("decisions", "folder." + id)
        for (k, v) in FeatureKV.list(area, prefix: "member.") {
            var set = Set(v.split(separator: ",").map(String.init))
            if set.remove(id) != nil { writeMembership(key: k, set) }
        }
    }

    // MARK: membership (a call can be in several folders)
    private static func writeMembership(key: String, _ set: Set<String>) {
        if set.isEmpty { FeatureKV.delete(area, key) } else { FeatureKV.set(area, key, set.sorted().joined(separator: ",")) }
    }
    static func folderIds(of meetingId: Int64) -> Set<String> {
        Set((FeatureKV.get(area, "member.\(meetingId)") ?? "").split(separator: ",").map(String.init))
    }
    static func add(meetingId: Int64, to folderId: String) {
        var s = folderIds(of: meetingId); s.insert(folderId); writeMembership(key: "member.\(meetingId)", s)
    }
    static func remove(meetingId: Int64, from folderId: String) {
        var s = folderIds(of: meetingId); s.remove(folderId); writeMembership(key: "member.\(meetingId)", s)
    }
    static func meetingIds(in folderId: String) -> Set<Int64> {
        var out = Set<Int64>()
        for (k, v) in FeatureKV.list(area, prefix: "member.") where v.split(separator: ",").contains(Substring(folderId)) {
            if let id = Int64(k.dropFirst("member.".count)) { out.insert(id) }
        }
        return out
    }
    static func isPinned(_ id: Int64) -> Bool { folderIds(of: id).contains(pinnedId) }

    // MARK: trash
    static func trash(id: Int64) { Database.shared.setDeleted(id: id, at: Date()) }
    static func restore(id: Int64) { Database.shared.setDeleted(id: id, at: nil) }
    static func purge(id: Int64) {
        CallEraser.erase(id: id)
    }
    /// Permanently delete calls that have been in Trash longer than `days`.
    @discardableResult
    static func purgeExpiredTrash(days: Int = 30, now: Date = Date()) -> Int {
        var n = 0
        for (m, at) in Database.shared.trashedMeetings() where now.timeIntervalSince(at) > Double(days) * 86400 {
            purge(id: m.id); n += 1
        }
        return n
    }

    // MARK: retention (off by default)
    static var retentionDays: Int {
        get { Int(FeatureKV.get(area, "retention.days") ?? "0") ?? 0 }
        set { FeatureKV.set(area, "retention.days", String(max(0, newValue))) }
    }
    /// Delete transcripts and audio of calls older than the retention window. Summaries stay.
    @discardableResult
    static func applyRetention(now: Date = Date()) -> Int {
        let days = retentionDays
        guard days > 0 else { return 0 }
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        let disposition = Set(Database.shared.meetings().filter { $0.startedAt < cutoff && $0.status == "done" }.map(\.id))
        let transcripts = Set(Database.shared.deleteSegments(startedBefore: cutoff))
        let ids = transcripts.union(disposition.filter { !AudioParts.parts(meetingId: $0, in: Database.audioDirectory()).isEmpty })
        for id in ids {
            for part in AudioParts.parts(meetingId: id, in: Database.audioDirectory()) { AudioVault.deleteAudio(for: part) }
        }
        return ids.count
    }

    // MARK: search
    struct Result: Identifiable { let id: Int64; let title: String; let date: Date; let snippet: String }

    /// Title, summary, transcript and your notes. Optional folder and "last N days" filters.
    static func search(_ query: String, in meetings: [Meeting], folderId: String? = nil, lastDays: Int? = nil,
                       transcriptFor: (Int64) -> String, notesFor: (Int64) -> String, now: Date = Date()) -> [Result] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        let terms = q.split(separator: " ").map(String.init)
        let inFolder = folderId.map { meetingIds(in: $0) }
        var out: [Result] = []
        for m in meetings {
            if let inFolder, !inFolder.contains(m.id) { continue }
            if let d = lastDays, now.timeIntervalSince(m.startedAt) > Double(d) * 86400 { continue }
            let fields: [(String, String)] = [("title", m.title), ("summary", m.summary), ("notes", notesFor(m.id)), ("transcript", transcriptFor(m.id))]
            let hay = fields.map { $0.1.lowercased() }.joined(separator: "\n")
            guard terms.allSatisfy({ hay.contains($0) }) else { continue }
            var snip = ""
            for (name, text) in fields {
                if let r = text.lowercased().range(of: terms[0]) {
                    let start = text.index(r.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
                    let end = text.index(r.upperBound, offsetBy: 60, limitedBy: text.endIndex) ?? text.endIndex
                    snip = "\(name): " + text[start..<end].replacingOccurrences(of: "\n", with: " ")
                    break
                }
            }
            out.append(Result(id: m.id, title: m.title, date: m.startedAt, snippet: snip))
        }
        return out
    }
}

/// Masks sensitive details. Used on demand and available to export.
enum Redactor {
    private static let rules: [(String, String)] = [
        ("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", "[email]"),
        ("\\b(?:\\d[ -]?){13,16}\\b", "[card number]"),
        ("\\b\\d{3}-\\d{2}-\\d{4}\\b", "[SSN]"),
        ("(?:\\+?1[ .-]?)?\\(?\\b\\d{3}\\)?[ .-]\\d{3}[ .-]\\d{4}\\b", "[phone]"),
    ]
    static func redact(_ text: String) -> String {
        var out = text
        for (pattern, repl) in rules {
            if let re = try? NSRegularExpression(pattern: pattern) {
                out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: repl)
            }
        }
        return out
    }
    /// Rewrites a call's transcript and summary in place. Not reversible.
    static func redactMeeting(id: Int64) {
        for seg in Database.shared.segments(meetingId: id) {
            let r = redact(seg.text)
            if r != seg.text { Database.shared.setSegmentText(id: seg.id, text: r) }
        }
        if let m = Database.shared.meetings().first(where: { $0.id == id }) {
            let r = redact(m.summary)
            if r != m.summary { Database.shared.setSummary(meetingId: id, summary: r) }
        }
    }
}

/// Which folder the sidebar list is showing.
@MainActor
final class LibraryState: ObservableObject {
    static let shared = LibraryState()
    @Published var activeFolder: String?      // nil = all calls
    @Published var tick = 0                   // bump to refresh after changes

    func ordered(_ meetings: [Meeting]) -> [Meeting] {
        guard let f = activeFolder else { return meetings }
        let ids = LibraryStore.meetingIds(in: f)
        return meetings.filter { ids.contains($0.id) }
    }
}
