import SwiftUI

// Overnight briefs: every calendar refresh pre-writes the brief for events in the next
// 36 hours and keeps it, so the call's note can show "what to know" from before it started.

enum PreBrief {
    static let area = "prep"
    static func key(_ e: UnifiedEvent) -> String { "prebrief." + PrepLogic.titleKey(e) }

    /// The event this call most likely belonged to (same rule as linkMeeting).
    static func event(for meetingStart: Date, in events: [UnifiedEvent]) -> UnifiedEvent? {
        events.filter { !$0.allDay && meetingStart >= $0.start.addingTimeInterval(-900) && meetingStart <= $0.end }
            .min { abs($0.start.timeIntervalSince(meetingStart)) < abs($1.start.timeIntervalSince(meetingStart)) }
    }

    static func upcoming(_ events: [UnifiedEvent], now: Date, hours: Double = 36) -> [UnifiedEvent] {
        events.filter { !$0.allDay && $0.start >= now.addingTimeInterval(-900) && $0.start <= now.addingTimeInterval(hours * 3600) }
    }

    /// Writes briefs for upcoming events; only stores when there is something to say, never overwrites with less.
    @MainActor static func refresh(events: [UnifiedEvent], model: PrepModel) {
        for e in upcoming(events, now: Date()) {
            let text = model.brief(for: e)
            if !text.isEmpty { FeatureKV.set(area, key(e), text) }
        }
    }

    static func stored(_ e: UnifiedEvent) -> String? { FeatureKV.get(area, key(e)) }

    static func tests() -> [(String, Bool)] {
        let t = Date(timeIntervalSince1970: 4_000_000)
        func ev(_ title: String, _ off: Double, allDay: Bool = false) -> UnifiedEvent {
            UnifiedEvent(id: title, source: "ICS", title: title, start: t.addingTimeInterval(off), end: t.addingTimeInterval(off + 1800), allDay: allDay, joinURL: nil, attendees: [], notes: "", location: "")
        }
        let list = [ev("Soon", 3600), ev("Far", 40 * 3600), ev("Holiday", 3600, allDay: true), ev("Earlier", -7200)]
        let up = upcoming(list, now: t).map { $0.title }
        let pick = event(for: t.addingTimeInterval(3700), in: [ev("A", 3600), ev("B", 20000)])
        return [
            ("PreBrief: only timed events in the next 36h are briefed", up == ["Soon"]),
            ("PreBrief: a call matches the event it started in", pick?.title == "A"),
            ("PreBrief: no event matches a call far from any event", event(for: t.addingTimeInterval(90000), in: [ev("A", 3600)]) == nil),
            ("PreBrief: store key is stable per event", key(ev("A", 3600)) == key(ev("A", 3600)) && key(ev("A", 3600)) != key(ev("A", 7200))),
        ]
    }
}

struct PreBriefSection: View {
    let meeting: Meeting
    @ObservedObject private var model = PrepModel.shared
    var body: some View {
        if let e = PreBrief.event(for: meeting.startedAt, in: model.events), let text = PreBrief.stored(e), !text.isEmpty {
            DisclosureGroup("Before this call") {
                Text(text).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
        }
    }
}
