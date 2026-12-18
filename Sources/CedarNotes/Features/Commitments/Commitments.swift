import SwiftUI
import UserNotifications

// Commitments tracker: promises and action items pulled from call summaries, with owner,
// due date, done state and local reminders. Everything stays on this Mac.

struct Commitment: Codable, Equatable, Identifiable {
    var id: String            // "<meetingId>|<lowercased text>"
    var meetingId: Int64
    var meetingTitle: String
    var text: String
    var owner: String         // "me" or a person's name
    var due: Date?
    var done: Bool = false
    var dismissed: Bool = false
    var created: Date
}

struct CommitmentNudge: Equatable { var id: String; var fire: Date; var title: String; var body: String }

enum Commitments {
    static let area = "commitments"

    // MARK: storage
    static func all() -> [Commitment] {
        guard let s = FeatureKV.get(area, "all"), let d = s.data(using: .utf8),
              let k = try? JSONDecoder().decode([Commitment].self, from: d) else { return [] }
        return k
    }
    static func save(_ items: [Commitment]) {
        let enc = JSONEncoder()
        if let d = try? enc.encode(items), let s = String(data: d, encoding: .utf8) { FeatureKV.set(area, "all", s) }
    }
    static func update(_ id: String, _ change: (inout Commitment) -> Void) {
        var items = all()
        if let i = items.firstIndex(where: { $0.id == id }) { change(&items[i]); save(items) }
    }

    // MARK: extraction
    static func dueDate(in text: String, now: Date, calendar: Calendar = .current) -> Date? {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }).map(String.init)
        let set = Set(words)
        let today = calendar.startOfDay(for: now)
        func plus(_ n: Int) -> Date { calendar.date(byAdding: .day, value: n, to: today) ?? today }
        // ISO date
        for w in words where w.count == 10 && w[w.index(w.startIndex, offsetBy: 4)] == "-" {
            let p = w.split(separator: "-").compactMap { Int($0) }
            if p.count == 3, let d = calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) { return d }
        }
        // Month + day
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        for (i, w) in words.enumerated() where i + 1 < words.count {
            guard w.count >= 3, let m = months.firstIndex(where: { w.hasPrefix($0) }) else { continue }
            let digits = words[i + 1].prefix(while: { $0.isNumber })
            guard let day = Int(digits), (1...31).contains(day) else { continue }
            let year = calendar.component(.year, from: now)
            guard var d = calendar.date(from: DateComponents(year: year, month: m + 1, day: day)) else { continue }
            if d < plus(-30) { d = calendar.date(from: DateComponents(year: year + 1, month: m + 1, day: day)) ?? d }
            return d
        }
        if set.contains("tomorrow") { return plus(1) }
        if set.contains("today") || set.contains("eod") || text.lowercased().contains("end of day") || text.lowercased().contains("end of the day") { return today }
        let lower = text.lowercased()
        if lower.contains("next week") { return plus(7) }
        if lower.contains("end of week") || lower.contains("end of the week") || set.contains("eow") {
            let wd = calendar.component(.weekday, from: today)
            let delta = (6 - wd + 7) % 7
            return plus(delta)
        }
        if lower.contains("end of month") || lower.contains("end of the month") {
            if let r = calendar.range(of: .day, in: .month, for: today), let d = calendar.date(from: {
                var c = calendar.dateComponents([.year, .month], from: today); c.day = r.count; return c }()) { return d }
        }
        let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        for (i, name) in days.enumerated() where set.contains(name) {
            let wd = calendar.component(.weekday, from: today) - 1
            var delta = (i - wd + 7) % 7
            if delta == 0 { delta = 7 }
            return plus(delta)
        }
        return nil
    }

    /// Items from a summary, with owner and due date. Untagged items are mine.
    static func extract(summary: String, myName: String, now: Date, calendar: Calendar = .current) -> [(text: String, owner: String, due: Date?)] {
        let me = Set(["me", "i", "you", "myself", myName.lowercased()].filter { !$0.isEmpty })
        let myFirst = myName.split(separator: " ").first.map { $0.lowercased() } ?? ""
        var out: [(String, String, Date?)] = []
        for item in PrepLogic.actionItems(in: summary) {
            var owner = "me", task = item
            if item.hasPrefix("["), let close = item.firstIndex(of: "]") {
                let o = item[item.index(after: item.startIndex)..<close].trimmingCharacters(in: .whitespaces)
                task = item[item.index(after: close)...].trimmingCharacters(in: .whitespaces)
                if !(me.contains(o.lowercased()) || (!myFirst.isEmpty && o.lowercased() == myFirst)) { owner = o }
            }
            if task.isEmpty { continue }
            out.append((task, owner, dueDate(in: task, now: now, calendar: calendar)))
        }
        return out
    }

    /// Merge new items from every finished call. Existing items (and ones you removed) are left alone.
    @discardableResult
    static func sync(now: Date = Date()) -> Int {
        var items = all()
        var known = Set(items.map { $0.id })
        var added = 0
        for m in Database.shared.meetings() where m.status == "done" && !m.summary.isEmpty {
            for e in extract(summary: m.summary, myName: PrepSettings.myName, now: m.endedAt ?? m.startedAt) {
                let id = "\(m.id)|\(e.text.lowercased())"
                if known.insert(id).inserted {
                    items.append(Commitment(id: id, meetingId: m.id, meetingTitle: m.title, text: e.text, owner: e.owner, due: e.due, created: now))
                    added += 1
                }
            }
        }
        if added > 0 { save(items) }
        return added
    }

    // MARK: nudges
    /// A reminder at 9am the day before and at 9am on the due day, for open items; an overdue
    /// item gets one reminder the next morning at 9am (only mine).
    static func nudgePlan(_ items: [Commitment], now: Date, calendar: Calendar = .current) -> [CommitmentNudge] {
        var out: [CommitmentNudge] = []
        func nine(_ d: Date) -> Date { calendar.date(bySettingHour: 9, minute: 0, second: 0, of: d) ?? d }
        for c in items where !c.done && !c.dismissed && c.owner == "me" {
            guard let due = c.due else { continue }
            let day = calendar.startOfDay(for: due)
            let before = nine(calendar.date(byAdding: .day, value: -1, to: day) ?? day)
            let onDay = nine(day)
            let late = nine(calendar.date(byAdding: .day, value: 1, to: day) ?? day)
            if before > now { out.append(CommitmentNudge(id: "cedar.commit.\(c.id).before", fire: before, title: "Due tomorrow", body: c.text)) }
            if onDay > now { out.append(CommitmentNudge(id: "cedar.commit.\(c.id).due", fire: onDay, title: "Due today", body: c.text)) }
            if late > now { out.append(CommitmentNudge(id: "cedar.commit.\(c.id).late", fire: late, title: "Overdue", body: c.text)) }
        }
        return out.sorted { $0.fire < $1.fire }.prefix(60).map { $0 }
    }

    static func scheduleNudges() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let plan = nudgePlan(all(), now: Date())
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        center.getPendingNotificationRequests { pending in
            center.removePendingNotificationRequests(withIdentifiers: pending.map { $0.identifier }.filter { $0.hasPrefix("cedar.commit.") })
            for n in plan {
                let content = UNMutableNotificationContent()
                content.title = n.title
                content.body = n.body
                content.sound = .default
                let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: n.fire)
                center.add(UNNotificationRequest(identifier: n.id, content: content,
                                                 trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
            }
        }
    }

    // MARK: tests
    static func tests() -> [(String, Bool)] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Denver") ?? .current
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 14))!  // Tuesday
        func day(_ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: d))! }
        let summary = "ACTION ITEMS\n- [Alex] send the contract by Friday\n- [Sam] share the data room tomorrow\n- review the deck on Dec 20\n- call the broker"
        let ex = extract(summary: summary, myName: "Alex Reed", now: now, calendar: cal)
        let mine = Commitment(id: "1|x", meetingId: 1, meetingTitle: "T", text: "send it", owner: "me", due: day(12, 11), created: now)
        var done = mine; done.id = "1|y"; done.done = true
        var theirs = mine; theirs.id = "1|z"; theirs.owner = "Sam"
        let plan = nudgePlan([mine, done, theirs], now: now, calendar: cal)
        let late = nudgePlan([mine], now: day(12, 12), calendar: cal)
        return [
            ("Commitments: weekday, tomorrow, next week, month-day, ISO",
             dueDate(in: "by Friday", now: now, calendar: cal) == day(12, 11)
                && dueDate(in: "tomorrow", now: now, calendar: cal) == day(12, 9)
                && dueDate(in: "by next week", now: now, calendar: cal) == day(12, 15)
                && dueDate(in: "on Dec 20th", now: now, calendar: cal) == day(12, 20)
                && dueDate(in: "by 2027-01-05", now: now, calendar: cal) == cal.date(from: DateComponents(year: 2027, month: 1, day: 5))
                && dueDate(in: "end of day", now: now, calendar: cal) == day(12, 8)
                && dueDate(in: "end of the week", now: now, calendar: cal) == day(12, 11)),
            ("Commitments: a Tuesday item due Tuesday goes to next Tuesday; no date gives nil",
             dueDate(in: "on Tuesday", now: now, calendar: cal) == day(12, 15) && dueDate(in: "send the contract", now: now, calendar: cal) == nil),
            ("Commitments: extraction splits owners and finds dates",
             ex.count == 4 && ex[0].owner == "me" && ex[0].due == day(12, 11) && ex[1].owner == "Sam" && ex[1].due == day(12, 9)
                && ex[2].due == day(12, 20) && ex[3].owner == "me" && ex[3].due == nil),
            ("Commitments: nudges only for my open dated items, at 9am before and on the day",
             plan.count == 3 && plan.allSatisfy { $0.id.hasPrefix("cedar.commit.1|x") }
                && plan[0].fire == cal.date(bySettingHour: 9, minute: 0, second: 0, of: day(12, 10))!),
            ("Commitments: past nudges are dropped; overdue item still gets the morning-after nudge",
             late.count == 1 && late[0].title == "Overdue"),
            ("Commitments: save and load round trip", {
                let before = all(); save([mine]); let r = all(); save(before); return r == [mine] }()),
        ]
    }
}

struct CommitmentsSidebarLink: View {
    var body: some View {
        Button { FeatureNav.shared.route = .commitments } label: {
            Label("Commitments", systemImage: "checklist")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
    }
}

struct CommitmentsRouteView: View {
    @State private var items: [Commitment] = []
    @State private var showDone = false
    @State private var scope = 0 // 0 mine, 1 others

    private var shown: [Commitment] {
        items.filter { !$0.dismissed && ($0.done == showDone) && (scope == 0 ? $0.owner == "me" : $0.owner != "me") }
            .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
    }
    private func reload() { items = Commitments.all() }
    private func change(_ id: String, _ f: @escaping (inout Commitment) -> Void) {
        Commitments.update(id, f); Commitments.scheduleNudges(); reload()
    }
    private func dueText(_ d: Date?) -> String {
        guard let d else { return "No date" }
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none
        return f.string(from: d)
    }

    private func otherSources(for item: Commitment) -> [Commitment] {
        let id = DealTimeline.commitmentKey(text: item.text, owner: item.owner)
        let deals = Set(LibraryStore.folders().filter { $0.name.hasPrefix("Deal: ") }.map(\.id))
        let contexts = LibraryStore.folderIds(of: item.meetingId).intersection(deals)
        guard !id.isEmpty, !contexts.isEmpty else { return [] }
        return items.filter { other in
            other.meetingId != item.meetingId && !other.dismissed &&
            !LibraryStore.folderIds(of: other.meetingId).isDisjoint(with: contexts) &&
            DealTimeline.commitmentKey(text: other.text, owner: other.owner) == id
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Commitments").font(.title2.weight(.semibold))
                Spacer()
                Button("Scan calls") { Commitments.sync(); Commitments.scheduleNudges(); reload() }
            }
            Picker("", selection: $scope) { Text("Mine").tag(0); Text("Waiting on others").tag(1) }.pickerStyle(.segmented).frame(maxWidth: 320)
            Toggle("Show completed", isOn: $showDone)
            if shown.isEmpty {
                Text(showDone ? "Nothing completed yet." : "Nothing open. Finished calls are scanned for action items automatically.")
                    .foregroundStyle(.secondary)
            }
            List(shown) { c in
                HStack(alignment: .top, spacing: 8) {
                    Button { change(c.id) { $0.done.toggle() } } label: { Image(systemName: c.done ? "checkmark.circle.fill" : "circle") }
                        .buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.owner == "me" ? c.text : "\(c.owner): \(c.text)").strikethrough(c.done)
                        HStack(spacing: 6) {
                            Text(dueText(c.due)).foregroundStyle((c.due ?? .distantFuture) < Calendar.current.startOfDay(for: Date()) && !c.done ? .red : .secondary)
                            Text("from \(c.meetingTitle)").foregroundStyle(.secondary)
                        }.font(.caption)
                        let repeats = otherSources(for: c)
                        if !repeats.isEmpty {
                            Text("Also noted in " + repeats.map(\.meetingTitle).joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Menu {
                        Button("Due today") { change(c.id) { $0.due = Calendar.current.startOfDay(for: Date()) } }
                        Button("Due tomorrow") { change(c.id) { $0.due = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date())) } }
                        Button("Due in a week") { change(c.id) { $0.due = Calendar.current.date(byAdding: .day, value: 7, to: Calendar.current.startOfDay(for: Date())) } }
                        Button("Clear date") { change(c.id) { $0.due = nil } }
                        Divider()
                        Button("Remove", role: .destructive) { change(c.id) { $0.dismissed = true } }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).frame(width: 28)
                }
            }
        }
        .padding(16)
        .onAppear { Commitments.sync(); Commitments.scheduleNudges(); reload() }
    }
}
