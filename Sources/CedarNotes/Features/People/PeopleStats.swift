import Foundation
import CSQLCipher

/// A year of meetings, computed locally. Call counts and durations come from the
/// meetings table; top people from extracted entities; topics from word frequency
/// over summaries and transcripts.
struct YearInReview {
    var year: Int
    var callCount: Int = 0
    var totalMinutes: Int = 0
    var longestCallMinutes: Int = 0
    var topPeople: [(name: String, calls: Int)] = []
    var topTopics: [(word: String, count: Int)] = []
    var busiestDay: String = ""       // "yyyy-MM-dd", "" when the year has no calls
    var busiestDayCalls: Int = 0
    var perMonthCalls: [Int] = Array(repeating: 0, count: 12)
}

enum PeopleStats {
    /// Years that have at least one visible call, newest first.
    static func yearsPresent(calendar: Calendar = .current) -> [Int] {
        var years = Set<Int>()
        for m in Database.shared.meetings() {
            years.insert(calendar.component(.year, from: m.startedAt))
        }
        return years.sorted(by: >)
    }

    static func compute(year: Int, calendar: Calendar = .current) -> YearInReview {
        var out = YearInReview(year: year)
        let meetings = Database.shared.meetings().filter {
            calendar.component(.year, from: $0.startedAt) == year && $0.status != "recording"
        }
        out.callCount = meetings.count
        var perDayCalls: [String: Int] = [:]
        var perDayMinutes: [String: Int] = [:]
        var textForTopics: [String] = []
        for m in meetings {
            let minutes = max(0, Int((m.endedAt ?? m.startedAt).timeIntervalSince(m.startedAt) / 60))
            out.totalMinutes += minutes
            out.longestCallMinutes = max(out.longestCallMinutes, minutes)
            let c = calendar.dateComponents([.year, .month, .day], from: m.startedAt)
            let dayKey = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
            perDayCalls[dayKey, default: 0] += 1
            perDayMinutes[dayKey, default: 0] += minutes
            if let month = c.month, (1...12).contains(month) { out.perMonthCalls[month - 1] += 1 }
            if !m.summary.isEmpty { textForTopics.append(m.summary) }
            let segments = Database.shared.segments(meetingId: m.id)
            if !segments.isEmpty {
                textForTopics.append(segments.map { $0.text }.joined(separator: "\n"))
            }
        }
        if let best = perDayCalls.max(by: { a, b in
            a.value != b.value ? a.value < b.value : (perDayMinutes[a.key] ?? 0) < (perDayMinutes[b.key] ?? 0)
        }) {
            out.busiestDay = best.key
            out.busiestDayCalls = best.value
        }
        out.topPeople = topPeople(meetingIds: meetings.map { $0.id })
        out.topTopics = topics(from: textForTopics.joined(separator: "\n"))
        return out
    }

    /// (canonical name, number of the year's calls it appears on), most calls first.
    private static func topPeople(meetingIds: [Int64], limit: Int = 10) -> [(name: String, calls: Int)] {
        guard !meetingIds.isEmpty else { return [] }
        var perName: [String: Set<Int64>] = [:]
        let stmt = Database.shared.prepare("SELECT name, meeting_id FROM entities WHERE kind = 'person';")
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let n = sqlite3_column_text(stmt, 0) else { continue }
            let mid = sqlite3_column_int64(stmt, 1)
            let name = PeopleStore.canonical(String(cString: n))
            perName[name, default: []].insert(mid)
        }
        sqlite3_finalize(stmt)
        let wanted = Set(meetingIds)
        var rows: [(name: String, calls: Int)] = []
        for (name, ids) in perName {
            let n = ids.intersection(wanted).count
            if n > 0 { rows.append((name: name, calls: n)) }
        }
        rows.sort { (a: (name: String, calls: Int), b: (name: String, calls: Int)) -> Bool in
            if a.calls != b.calls { return a.calls > b.calls }
            return a.name < b.name
        }
        return Array(rows.prefix(limit))
    }

    private static let stop: Set<String> = ["the","a","an","and","or","but","so","to","of","in","on","at","for","with","is","are","was","were","be","been","it","its","that","this","these","those","i","you","we","they","he","she","them","us","my","our","your","their","um","uh","yeah","okay","ok","like","just","really","very","have","has","had","do","does","did","not","no","yes","there","here","what","when","where","who","how","if","then","than","as","from","by","about","into","out","up","down","over","can","could","would","should","will","going","gonna","get","got","one","thing","things","kind","sort","some","any","all","more","also","know","think","right","well","now","let","lets","say","said","see","want","make","made","much","lot","bit","way","back","good","sure","mean","take","go","goes","come","came","put","look","looking","need","needs","maybe","probably","actually","basically","stuff","something","anything","everything","everyone","someone","anyone","none","done"]

    /// (word, count) pairs for the year's most-used content words.
    static func topics(from text: String, limit: Int = 10) -> [(word: String, count: Int)] {
        var freq: [String: Int] = [:]
        for raw in text.lowercased().split(whereSeparator: { !$0.isLetter }) {
            let w = String(raw)
            if w.count >= 4 && !stop.contains(w) { freq[w, default: 0] += 1 }
        }
        return freq
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit)
            .map { ($0.key, $0.value) }
    }
}
