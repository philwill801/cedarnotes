import Foundation

// Minimal, dependency-free iCalendar (.ics) reader: VEVENT only, with line
// unfolding, TZID / UTC / floating / all-day times, attendees, EXDATE,
// RECURRENCE-ID overrides and a practical RRULE subset (DAILY, WEEKLY with
// BYDAY, MONTHLY, YEARLY, INTERVAL, COUNT, UNTIL).

struct PrepPerson: Equatable {
    var name: String
    var email: String
}

struct ICSRule {
    enum Freq { case daily, weekly, monthly, yearly }
    var freq: Freq = .daily
    var interval: Int = 1
    var count: Int? = nil
    var until: Date? = nil
    /// Calendar weekday numbers (Sunday = 1 ... Saturday = 7).
    var byDay: [Int] = []
}

struct ICSEvent {
    var uid: String = ""
    var summary: String = ""
    var start: Date = Date(timeIntervalSince1970: 0)
    var end: Date = Date(timeIntervalSince1970: 0)
    var allDay: Bool = false
    var timeZone: TimeZone = TimeZone.current
    var location: String = ""
    var notes: String = ""
    var cancelled: Bool = false
    var attendees: [PrepPerson] = []
    var rule: ICSRule? = nil
    var exdates: [Date] = []
    var recurrenceId: Date? = nil
}

struct ICSOccurrence: Equatable {
    var uid: String
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
    var location: String
    var notes: String
    var attendees: [PrepPerson]
}

enum ICS {

    // MARK: - Lines and properties

    struct Property {
        var name: String
        var params: [String: String]
        var value: String
    }

    static func unfold(_ text: String) -> [String] {
        var t = text.replacingOccurrences(of: "\r\n", with: "\n")
        t = t.replacingOccurrences(of: "\r", with: "\n")
        var out: [String] = []
        for raw in t.components(separatedBy: "\n") {
            if let first = raw.first, (first == " " || first == "\t"), !out.isEmpty {
                out[out.count - 1] += String(raw.dropFirst())
            } else {
                out.append(raw)
            }
        }
        return out.filter { !$0.isEmpty }
    }

    static func parseProperty(_ line: String) -> Property? {
        var inQuotes = false
        var colonIndex: String.Index? = nil
        var i = line.startIndex
        while i < line.endIndex {
            let ch = line[i]
            if ch == "\"" { inQuotes.toggle() }
            if ch == ":" && !inQuotes { colonIndex = i; break }
            i = line.index(after: i)
        }
        guard let ci = colonIndex else { return nil }
        let head = String(line[line.startIndex..<ci])
        let value = String(line[line.index(after: ci)...])
        // Split head on ';' outside quotes.
        var parts: [String] = []
        var cur = ""
        var q = false
        for ch in head {
            if ch == "\"" { q.toggle(); cur.append(ch); continue }
            if ch == ";" && !q { parts.append(cur); cur = ""; continue }
            cur.append(ch)
        }
        parts.append(cur)
        guard let nameRaw = parts.first, !nameRaw.isEmpty else { return nil }
        var params: [String: String] = [:]
        for p in parts.dropFirst() {
            if let eq = p.firstIndex(of: "=") {
                let k = String(p[p.startIndex..<eq]).uppercased()
                var v = String(p[p.index(after: eq)...])
                v = v.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                params[k] = v
            }
        }
        return Property(name: nameRaw.uppercased(), params: params, value: value)
    }

    static func unescape(_ s: String) -> String {
        var out = ""
        var escaping = false
        for ch in s {
            if escaping {
                if ch == "n" || ch == "N" { out.append("\n") } else { out.append(ch) }
                escaping = false
            } else if ch == "\\" {
                escaping = true
            } else {
                out.append(ch)
            }
        }
        return out
    }

    // MARK: - Dates

    /// Returns the date, whether it was a date-only value, and the zone used.
    static func parseDate(_ value: String, tzid: String?) -> (date: Date, allDay: Bool, zone: TimeZone)? {
        let v = value.trimmingCharacters(in: .whitespaces)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        if v.count == 8 {
            let zone = tzid.flatMap { TimeZone(identifier: $0) } ?? TimeZone.current
            f.timeZone = zone
            f.dateFormat = "yyyyMMdd"
            guard let d = f.date(from: v) else { return nil }
            return (d, true, zone)
        }
        if v.hasSuffix("Z") {
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            guard let d = f.date(from: v) else { return nil }
            return (d, false, TimeZone(identifier: "UTC") ?? TimeZone.current)
        }
        let zone = tzid.flatMap { TimeZone(identifier: $0) } ?? TimeZone.current
        f.timeZone = zone
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        guard let d = f.date(from: v) else { return nil }
        return (d, false, zone)
    }

    // MARK: - RRULE

    static func parseRule(_ value: String) -> ICSRule? {
        var rule = ICSRule()
        var sawFreq = false
        for part in value.components(separatedBy: ";") {
            let kv = part.components(separatedBy: "=")
            guard kv.count == 2 else { continue }
            let key = kv[0].uppercased()
            let val = kv[1]
            switch key {
            case "FREQ":
                switch val.uppercased() {
                case "DAILY": rule.freq = .daily; sawFreq = true
                case "WEEKLY": rule.freq = .weekly; sawFreq = true
                case "MONTHLY": rule.freq = .monthly; sawFreq = true
                case "YEARLY": rule.freq = .yearly; sawFreq = true
                default: return nil
                }
            case "INTERVAL":
                rule.interval = max(1, Int(val) ?? 1)
            case "COUNT":
                rule.count = Int(val)
            case "UNTIL":
                if let p = parseDate(val, tzid: nil) {
                    // Date-only UNTIL is inclusive of that whole day.
                    rule.until = p.allDay ? p.date.addingTimeInterval(86399) : p.date
                }
            case "BYDAY":
                let map: [String: Int] = ["SU": 1, "MO": 2, "TU": 3, "WE": 4, "TH": 5, "FR": 6, "SA": 7]
                var days: [Int] = []
                for d in val.components(separatedBy: ",") {
                    let code = String(d.uppercased().suffix(2))
                    if let n = map[code] { days.append(n) }
                }
                rule.byDay = days
            default:
                break
            }
        }
        return sawFreq ? rule : nil
    }

    // MARK: - Parse a whole file

    static func parse(_ text: String) -> [ICSEvent] {
        var events: [ICSEvent] = []
        var cur: ICSEvent? = nil
        var inAlarm = false
        var startZone: TimeZone? = nil
        var rawEndAllDay = false
        var hasEnd = false
        for line in unfold(text) {
            let upper = line.uppercased()
            if upper == "BEGIN:VEVENT" {
                cur = ICSEvent()
                inAlarm = false
                startZone = nil
                rawEndAllDay = false
                hasEnd = false
                continue
            }
            if upper == "END:VEVENT" {
                if var e = cur {
                    if !hasEnd {
                        e.end = e.allDay ? e.start.addingTimeInterval(86400) : e.start
                    }
                    _ = rawEndAllDay
                    events.append(e)
                }
                cur = nil
                continue
            }
            if upper == "BEGIN:VALARM" { inAlarm = true; continue }
            if upper == "END:VALARM" { inAlarm = false; continue }
            guard cur != nil, !inAlarm, let p = parseProperty(line) else { continue }
            switch p.name {
            case "UID": cur?.uid = p.value
            case "SUMMARY": cur?.summary = unescape(p.value)
            case "LOCATION": cur?.location = unescape(p.value)
            case "DESCRIPTION": cur?.notes = unescape(p.value)
            case "STATUS": cur?.cancelled = p.value.uppercased() == "CANCELLED"
            case "DTSTART":
                if let r = parseDate(p.value, tzid: p.params["TZID"]) {
                    cur?.start = r.date
                    cur?.allDay = r.allDay
                    cur?.timeZone = r.zone
                    startZone = r.zone
                }
            case "DTEND":
                if let r = parseDate(p.value, tzid: p.params["TZID"] ?? startZone?.identifier) {
                    cur?.end = r.date
                    hasEnd = true
                    rawEndAllDay = r.allDay
                }
            case "DURATION":
                if let s = durationSeconds(p.value), let start = cur?.start {
                    cur?.end = start.addingTimeInterval(s)
                    hasEnd = true
                }
            case "RRULE": cur?.rule = parseRule(p.value)
            case "EXDATE":
                for v in p.value.components(separatedBy: ",") {
                    if let r = parseDate(v, tzid: p.params["TZID"] ?? startZone?.identifier) {
                        // All-day exdates match the event's start time-of-day (midnight).
                        cur?.exdates.append(r.date)
                    }
                }
            case "RECURRENCE-ID":
                if let r = parseDate(p.value, tzid: p.params["TZID"] ?? startZone?.identifier) {
                    cur?.recurrenceId = r.date
                }
            case "ATTENDEE", "ORGANIZER":
                let cutype = (p.params["CUTYPE"] ?? "").uppercased()
                if cutype == "ROOM" || cutype == "RESOURCE" { break }
                var email = p.value
                if email.lowercased().hasPrefix("mailto:") { email = String(email.dropFirst(7)) }
                email = email.lowercased().trimmingCharacters(in: .whitespaces)
                let name = (p.params["CN"] ?? "").trimmingCharacters(in: .whitespaces)
                if !email.isEmpty || !name.isEmpty {
                    let person = PrepPerson(name: name.isEmpty ? PrepText.nameFromEmail(email) : name, email: email)
                    if !(cur?.attendees.contains(where: { $0.email == person.email && !email.isEmpty }) ?? false) {
                        cur?.attendees.append(person)
                    }
                }
            default: break
            }
        }
        return events
    }

    /// "PT1H30M", "P1D", "PT45M" to seconds.
    static func durationSeconds(_ v: String) -> TimeInterval? {
        var s = v.uppercased()
        guard s.hasPrefix("P") || s.hasPrefix("-P") || s.hasPrefix("+P") else { return nil }
        s = s.replacingOccurrences(of: "+", with: "")
        let negative = s.hasPrefix("-")
        s = s.replacingOccurrences(of: "-", with: "")
        s.removeFirst() // P
        var total: TimeInterval = 0
        var num = ""
        var inTime = false
        for ch in s {
            if ch == "T" { inTime = true; continue }
            if ch.isNumber { num.append(ch); continue }
            guard let n = Double(num) else { return nil }
            num = ""
            switch ch {
            case "W": total += n * 7 * 86400
            case "D": total += n * 86400
            case "H": total += n * 3600
            case "M": total += inTime ? n * 60 : 0
            case "S": total += n
            default: return nil
            }
        }
        return negative ? -total : total
    }

    // MARK: - Expansion

    /// All occurrences overlapping [from, to), recurring events expanded.
    static func occurrences(of events: [ICSEvent], from: Date, to: Date) -> [ICSOccurrence] {
        var overrideStarts: [String: [Date]] = [:]
        for e in events {
            if let r = e.recurrenceId { overrideStarts[e.uid, default: []].append(r) }
        }
        var out: [ICSOccurrence] = []
        for e in events where !e.cancelled {
            if e.recurrenceId != nil {
                if e.end > from && e.start < to { out.append(single(e, start: e.start, end: e.end)) }
                continue
            }
            for (s, en) in expand(e, from: from, to: to, skip: overrideStarts[e.uid] ?? []) {
                out.append(single(e, start: s, end: en))
            }
        }
        out.sort { $0.start < $1.start }
        return out
    }

    private static func single(_ e: ICSEvent, start: Date, end: Date) -> ICSOccurrence {
        ICSOccurrence(uid: e.uid, title: e.summary, start: start, end: end, allDay: e.allDay,
                      location: e.location, notes: e.notes, attendees: e.attendees)
    }

    static func expand(_ e: ICSEvent, from: Date, to: Date, skip: [Date]) -> [(Date, Date)] {
        let duration = e.end.timeIntervalSince(e.start)
        guard let rule = e.rule else {
            return (e.end > from && e.start < to) ? [(e.start, e.end)] : []
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = e.timeZone
        cal.firstWeekday = 2
        var out: [(Date, Date)] = []
        var emitted = 0
        var k = 0
        let maxIterations = 3000
        outer: while k < maxIterations {
            var cands: [Date] = []
            let step = k * rule.interval
            switch rule.freq {
            case .daily:
                if let d = cal.date(byAdding: .day, value: step, to: e.start) { cands = [d] }
            case .monthly:
                if let d = cal.date(byAdding: .month, value: step, to: e.start) { cands = [d] }
            case .yearly:
                if let d = cal.date(byAdding: .year, value: step, to: e.start) { cands = [d] }
            case .weekly:
                if rule.byDay.isEmpty {
                    if let d = cal.date(byAdding: .weekOfYear, value: step, to: e.start) { cands = [d] }
                } else if let weekStart = cal.dateInterval(of: .weekOfYear, for: e.start)?.start {
                    var dc = cal.dateComponents([.year, .month, .day], from: weekStart)
                    let tc = cal.dateComponents([.hour, .minute, .second], from: e.start)
                    dc.hour = tc.hour
                    dc.minute = tc.minute
                    dc.second = tc.second
                    if let base0 = cal.date(from: dc),
                       let base = cal.date(byAdding: .weekOfYear, value: step, to: base0) {
                        for wd in rule.byDay {
                            let offset = (wd + 5) % 7 // Monday = 0 ... Sunday = 6
                            if let d = cal.date(byAdding: .day, value: offset, to: base) { cands.append(d) }
                        }
                    }
                }
            }
            if cands.isEmpty { break }
            cands.sort()
            for d in cands {
                if d < e.start { continue }
                if let u = rule.until, d > u { break outer }
                if d >= to { break outer }
                emitted += 1
                if let c = rule.count, emitted > c { break outer }
                if e.exdates.contains(d) || skip.contains(d) { continue }
                let endDate = d.addingTimeInterval(duration)
                if endDate > from { out.append((d, endDate)) }
            }
            k += 1
        }
        return out
    }
}

enum PrepText {
    /// "jane.doe@acme.example" becomes "Jane Doe".
    static func nameFromEmail(_ email: String) -> String {
        let local = email.split(separator: "@").first.map(String.init) ?? email
        let words = local.replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ")
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    static func normalize(_ s: String) -> String {
        let lower = s.lowercased()
        return String(lower.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// First meeting-join link found in the text (Zoom, Meet, Teams, Webex).
    static func joinURL(in text: String) -> URL? {
        guard let regex = try? NSRegularExpression(pattern: "https?://[^\\s<>\"\\\\)]+", options: []) else { return nil }
        let ns = text as NSString
        let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com"]
        for m in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            let s = ns.substring(with: m.range)
            guard let url = URL(string: s), let host = url.host?.lowercased() else { continue }
            if hosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return url }
        }
        return nil
    }
}
