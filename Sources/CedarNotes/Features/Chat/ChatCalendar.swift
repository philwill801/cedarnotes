import Foundation
import EventKit
import AppKit

/// "Add a follow-up to Calendar" from a chat answer, with a conflict check:
/// picks the first free slot at or after the wanted start and says so.
enum ChatCalendar {
    struct Slot: Equatable { var start: Date; var end: Date }

    /// First start (stepping by `step`) at or after `want` where [start, start+length) overlaps none of `busy`.
    static func firstFree(want: Date, length: TimeInterval, busy: [Slot], step: TimeInterval = 900, limit: Int = 96) -> Date {
        var s = want
        for _ in 0..<limit {
            let e = s.addingTimeInterval(length)
            if !busy.contains(where: { $0.start < e && $0.end > s }) { return s }
            s = s.addingTimeInterval(step)
        }
        return want
    }

    static func title(from answer: String) -> String {
        let first = answer.split(separator: "\n").first.map(String.init) ?? ""
        let t = first.trimmingCharacters(in: CharacterSet(charactersIn: "-*# \t"))
        return "Follow up: " + String(t.prefix(60))
    }

    /// Tomorrow at 10:00 local.
    static func defaultStart(now: Date, calendar: Calendar = .current) -> Date {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now
        return calendar.date(bySettingHour: 10, minute: 0, second: 0, of: tomorrow) ?? tomorrow
    }

    @MainActor static func add(answer: String) {
        let store = EKEventStore()
        store.requestFullAccessToEvents { granted, _ in
            DispatchQueue.main.async {
                guard granted else { _ = ChatActions.confirm("Calendar access is off", "Allow CedarNotes under Privacy & Security > Calendars."); return }
                let want = defaultStart(now: Date())
                let existing = store.events(matching: store.predicateForEvents(withStart: want, end: want.addingTimeInterval(86400), calendars: nil))
                    .filter { !$0.isAllDay }.map { Slot(start: $0.startDate, end: $0.endDate) }
                let start = firstFree(want: want, length: 1800, busy: existing)
                let moved = start != want
                let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short
                let detail = "\(title(from: answer))\n\(df.string(from: start)), 30 minutes" + (moved ? "\nYour 10:00 tomorrow is busy, so this is the next free slot." : "")
                guard ChatActions.confirm("Add to your calendar?", detail) else { return }
                let ev = EKEvent(eventStore: store)
                ev.title = title(from: answer)
                ev.notes = String(answer.prefix(3000))
                ev.startDate = start; ev.endDate = start.addingTimeInterval(1800)
                ev.calendar = store.defaultCalendarForNewEvents
                do { try store.save(ev, span: .thisEvent) } catch { _ = ChatActions.confirm("Could not save the event", error.localizedDescription) }
            }
        }
    }

    static func tests() -> [(String, Bool)] {
        let t0 = Date(timeIntervalSince1970: 3_000_000)
        let busy = [Slot(start: t0, end: t0.addingTimeInterval(3600)), Slot(start: t0.addingTimeInterval(3600), end: t0.addingTimeInterval(5400))]
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let ds = defaultStart(now: Date(timeIntervalSince1970: 0), calendar: cal)
        return [
            ("ChatCalendar: free time is kept as asked", firstFree(want: t0.addingTimeInterval(7200), length: 1800, busy: busy) == t0.addingTimeInterval(7200)),
            ("ChatCalendar: busy time moves to the next free slot", firstFree(want: t0, length: 1800, busy: busy) == t0.addingTimeInterval(5400)),
            ("ChatCalendar: back-to-back events do not conflict", firstFree(want: t0.addingTimeInterval(5400), length: 1800, busy: busy) == t0.addingTimeInterval(5400)),
            ("ChatCalendar: title comes from the first line", title(from: "- Send the deck to Priya\nmore") == "Follow up: Send the deck to Priya"),
            ("ChatCalendar: default start is tomorrow 10:00", cal.component(.hour, from: ds) == 10 && cal.component(.day, from: ds) == 2),
        ]
    }
}
