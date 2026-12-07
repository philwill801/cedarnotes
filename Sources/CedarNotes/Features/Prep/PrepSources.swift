import Foundation
import EventKit
import UserNotifications
import AppKit

// Calendar sources for Prep: Apple Calendar (EventKit, which carries Outlook,
// Exchange, iCloud and any Google account added in macOS), ICS subscription
// URLs, and the existing Google Calendar connection. Read-only.

enum PrepSettings {
    private static let d = UserDefaults.standard
    static var icsURLs: [String] {
        get { d.stringArray(forKey: "prep.icsURLs") ?? [] }
        set { d.set(newValue, forKey: "prep.icsURLs") }
    }
    static var useAppleCalendar: Bool {
        get { d.bool(forKey: "prep.useAppleCalendar") }
        set { d.set(newValue, forKey: "prep.useAppleCalendar") }
    }
    static var notifyStartingSoon: Bool {
        get { d.object(forKey: "prep.notifySoon") == nil ? true : d.bool(forKey: "prep.notifySoon") }
        set { d.set(newValue, forKey: "prep.notifySoon") }
    }
    static var notifyNotesReady: Bool {
        get { d.object(forKey: "prep.notifyReady") == nil ? true : d.bool(forKey: "prep.notifyReady") }
        set { d.set(newValue, forKey: "prep.notifyReady") }
    }
    static var leadMinutes: Int {
        get { let v = d.integer(forKey: "prep.leadMinutes"); return v == 0 ? 5 : v }
        set { d.set(newValue, forKey: "prep.leadMinutes") }
    }
    /// Comma-separated domains that count as "inside" for follow-up drafts.
    static var myDomains: String {
        get { d.string(forKey: "prep.myDomains") ?? "" }
        set { d.set(newValue, forKey: "prep.myDomains") }
    }
    static var myName: String {
        get { d.string(forKey: "prep.myName") ?? "" }
        set { d.set(newValue, forKey: "prep.myName") }
    }
    static var domainList: [String] {
        myDomains.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" }).map { String($0).lowercased() }
    }
}

enum AppleCalendarSource {
    static let store = EKEventStore()

    static var isAuthorized: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    static var statusText: String {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return "Connected"
        case .denied: return "Denied in System Settings > Privacy & Security > Calendars"
        case .restricted: return "Restricted on this Mac"
        case .writeOnly: return "Write-only access; full access needed"
        default: return "Not connected yet"
        }
    }

    static func requestAccess(_ done: @escaping (Bool) -> Void) {
        store.requestFullAccessToEvents { granted, _ in
            DispatchQueue.main.async { done(granted) }
        }
    }

    static func events(from: Date, to: Date) -> [UnifiedEvent] {
        guard isAuthorized else { return [] }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        var out: [UnifiedEvent] = []
        for ek in store.events(matching: predicate) {
            if ek.status == .canceled { continue }
            var people: [PrepPerson] = []
            for p in ek.attendees ?? [] {
                if p.isCurrentUser { continue }
                if p.participantType == .room || p.participantType == .resource { continue }
                var email = ""
                if p.url.scheme?.lowercased() == "mailto" {
                    email = p.url.absoluteString.replacingOccurrences(of: "mailto:", with: "", options: .caseInsensitive).lowercased()
                }
                let name = (p.name ?? "").trimmingCharacters(in: .whitespaces)
                people.append(PrepPerson(name: name.isEmpty ? PrepText.nameFromEmail(email) : name, email: email))
            }
            let notes = ek.notes ?? ""
            let location = ek.location ?? ""
            var join = ek.url.flatMap { PrepText.joinURL(in: $0.absoluteString) }
            if join == nil { join = PrepText.joinURL(in: location + " " + notes) }
            out.append(UnifiedEvent(
                id: "ek:" + (ek.eventIdentifier ?? UUID().uuidString) + ":" + String(Int(ek.startDate.timeIntervalSince1970)),
                source: "Calendar",
                title: ek.title ?? "(No title)",
                start: ek.startDate,
                end: ek.endDate,
                allDay: ek.isAllDay,
                joinURL: join,
                attendees: people,
                notes: notes,
                location: location
            ))
        }
        return out
    }
}

enum ICSSubscriptions {
    static func normalizedURL(_ s: String) -> URL? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.lowercased().hasPrefix("webcal://") { t = "https://" + t.dropFirst(9) }
        guard let u = URL(string: t), let scheme = u.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        return u
    }

    static func fetch(_ urlString: String, from: Date, to: Date) async throws -> [UnifiedEvent] {
        guard let url = normalizedURL(urlString) else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return [] }
        let parsed = ICS.parse(text)
        return PrepLogic.unified(from: ICS.occurrences(of: parsed, from: from, to: to), source: "ICS")
    }
}

enum PrepNotifier {
    private static var available: Bool { Bundle.main.bundleIdentifier != nil }

    static func requestPermission() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Replace all pending "starting soon" notifications with the plan.
    static func apply(_ plan: [PlannedNotification]) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { pending in
            let old = pending.map { $0.identifier }.filter { $0.hasPrefix("cedar.prep.soon.") }
            center.removePendingNotificationRequests(withIdentifiers: old)
            for p in plan {
                let content = UNMutableNotificationContent()
                content.title = p.title
                content.body = p.body
                content.sound = .default
                let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: p.fireDate)
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                center.add(UNNotificationRequest(identifier: p.id, content: content, trigger: trigger))
            }
        }
    }

    static func clearSoon() {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { pending in
            let old = pending.map { $0.identifier }.filter { $0.hasPrefix("cedar.prep.soon.") }
            center.removePendingNotificationRequests(withIdentifiers: old)
        }
    }

    static func notesReady(title: String) {
        guard available, PrepSettings.notifyNotesReady else { return }
        let content = UNMutableNotificationContent()
        content.title = "Notes ready"
        content.body = title
        content.sound = .default
        let req = UNNotificationRequest(identifier: "cedar.prep.ready." + UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
