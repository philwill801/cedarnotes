import Foundation
import CSQLCipher

/// Holds the merged upcoming-meetings list and keeps it fresh.
@MainActor
final class PrepModel: ObservableObject {
    static let shared = PrepModel()

    @Published private(set) var events: [UnifiedEvent] = []
    @Published private(set) var lastError: String = ""
    @Published private(set) var refreshing = false
    @Published var tick = 0 // bumps when settings change so views reload

    private var timer: Timer?
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        PrepStore.createTables()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    func refresh() {
        if refreshing { return }
        refreshing = true
        let from = Date().addingTimeInterval(-900)
        let to = Date().addingTimeInterval(7 * 86400)
        let useApple = PrepSettings.useAppleCalendar
        let urls = PrepSettings.icsURLs
        let accounts = CalendarMonitor.shared.accounts
        Task {
            var lists: [[UnifiedEvent]] = []
            var errors: [String] = []
            if useApple { lists.append(AppleCalendarSource.events(from: from, to: to)) }
            for u in urls {
                do { lists.append(try await ICSSubscriptions.fetch(u, from: from, to: to)) }
                catch { errors.append("Calendar link: \(error.localizedDescription)") }
            }
            for account in accounts {
                do {
                    let g = try await GoogleCalendar.events(account: account, from: from, to: to)
                    lists.append(g.map { PrepModel.unified($0) })
                } catch {
                    errors.append("Google (\(account.id)): \(error.localizedDescription)")
                }
            }
            let merged = PrepLogic.merge(lists)
            self.events = merged
            self.lastError = errors.first ?? ""
            self.refreshing = false
            self.tick += 1
            self.scheduleNotifications()
            PreBrief.refresh(events: merged, model: self)
        }
    }

    static func unified(_ g: CalendarEvent) -> UnifiedEvent {
        UnifiedEvent(
            id: "g:" + g.accountId + ":" + g.id,
            source: "Google",
            title: g.title,
            start: g.start,
            end: g.end,
            allDay: false,
            joinURL: g.joinURL,
            attendees: g.attendees.map { PrepPerson(name: $0, email: "") },
            notes: "",
            location: "",
            accountId: g.accountId
        )
    }

    static func calendarEvent(_ e: UnifiedEvent) -> CalendarEvent {
        CalendarEvent(id: e.id, accountId: e.accountId, title: e.title, start: e.start, end: e.end,
                      joinURL: e.joinURL, attendees: e.attendees.map { $0.name })
    }

    func scheduleNotifications() {
        if PrepSettings.notifyStartingSoon {
            let plan = PrepLogic.planStartingSoon(events: events, now: Date(), leadMinutes: PrepSettings.leadMinutes)
            PrepNotifier.apply(plan)
        } else {
            PrepNotifier.clearSoon()
        }
    }

    func pastMeetings(limit: Int = 300) -> [PrepPastMeeting] {
        Database.shared.meetings().filter { $0.status == "done" }.prefix(limit).map { m in
            let ents = Database.shared.entities(meetingId: m.id)
            return PrepPastMeeting(id: m.id, title: m.title, date: m.startedAt, people: ents.people, orgs: ents.organizations, summary: m.summary)
        }
    }

    func brief(for event: UnifiedEvent) -> String {
        let b = PrepLogic.buildBrief(event: event, past: pastMeetings(), now: Date())
        return PrepLogic.briefText(event: event, brief: b)
    }

    // MARK: - After a call

    /// Remember who was invited to the calendar event this call belongs to.
    func linkMeeting(id: Int64) {
        guard let m = Database.shared.meetings().first(where: { $0.id == id }) else { return }
        let candidates = events.filter { e in
            !e.allDay && m.startedAt >= e.start.addingTimeInterval(-900) && m.startedAt <= e.end
        }
        guard let best = candidates.min(by: { abs($0.start.timeIntervalSince(m.startedAt)) < abs($1.start.timeIntervalSince(m.startedAt)) }) else { return }
        PrepStore.saveLink(meetingId: id, title: best.title, attendees: best.attendees)
    }

    func watchForNotes(id: Int64) {
        guard PrepSettings.notifyNotesReady else { return }
        Task {
            for _ in 0..<40 {
                if let m = Database.shared.meetings().first(where: { $0.id == id }),
                   !m.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    PrepNotifier.notesReady(title: m.title)
                    return
                }
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }
}

/// prep_links: which calendar guests belonged to which call.
enum PrepStore {
    static func createTables() {
        Database.shared.exec("CREATE TABLE IF NOT EXISTS prep_links (meeting_id INTEGER PRIMARY KEY, event_title TEXT NOT NULL DEFAULT '', attendees TEXT NOT NULL DEFAULT '');")
    }

    static func saveLink(meetingId: Int64, title: String, attendees: [PrepPerson]) {
        guard let stmt = Database.shared.prepare("INSERT OR REPLACE INTO prep_links (meeting_id, event_title, attendees) VALUES (?, ?, ?);") else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, meetingId)
        Database.shared.bindText(stmt, 2, title)
        Database.shared.bindText(stmt, 3, PrepLogic.encodePeople(attendees))
        _ = sqlite3_step(stmt)
    }

    static func link(meetingId: Int64) -> (title: String, attendees: [PrepPerson])? {
        guard let stmt = Database.shared.prepare("SELECT event_title, attendees FROM prep_links WHERE meeting_id = ?;") else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, meetingId)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return (Database.shared.columnText(stmt, 0), PrepLogic.decodePeople(Database.shared.columnText(stmt, 1)))
    }
}
