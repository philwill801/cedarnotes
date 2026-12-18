import Foundation

enum PrepTests {
    static func iso(_ s: String) -> Date { ISO8601DateFormatter().date(from: s) ?? Date(timeIntervalSince1970: 0) }

    static func ics(_ lines: [String]) -> String {
        (["BEGIN:VCALENDAR", "VERSION:2.0"] + lines + ["END:VCALENDAR"]).joined(separator: "\r\n")
    }

    static func localParts(_ d: Date, _ tz: String) -> (weekday: Int, hour: Int, day: Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: tz) ?? TimeZone.current
        return (cal.component(.weekday, from: d), cal.component(.hour, from: d), cal.component(.day, from: d))
    }

    @MainActor static func run() -> [(String, Bool)] {
        var r: [(String, Bool)] = []
        let wideFrom = iso("2026-01-01T00:00:00Z")
        let wideTo = iso("2026-06-01T00:00:00Z")

        // ICS: TZID, UTC, folding, escapes
        do {
            let text = ics([
                "BEGIN:VEVENT", "UID:a1", "SUMMARY:Planning\\, Q1",
                "DTSTART;TZID=America/New_York:20260105T090000",
                "DTEND;TZID=America/New_York:20260105T100000",
                "DESCRIPTION:Agenda line one\\nJoin https://zoom.us/j/12345",
                " 6789 extra", "END:VEVENT",
            ])
            let ev = ICS.parse(text)
            let ok1 = ev.count == 1 && ev[0].summary == "Planning, Q1"
            r.append(("ICS TZID start converts to UTC and text unescapes", ok1 && ev[0].start == iso("2026-01-05T14:00:00Z") && ev[0].end == iso("2026-01-05T15:00:00Z")))
            r.append(("ICS folded lines are joined", ev.first?.notes.contains("123456789 extra") ?? false))
            let occ = ICS.occurrences(of: ev, from: wideFrom, to: wideTo)
            let u = PrepLogic.unified(from: occ, source: "ICS")
            r.append(("ICS join link is found in the description", u.first?.joinURL?.host == "zoom.us"))
        }
        do {
            let ev = ICS.parse(ics(["BEGIN:VEVENT", "UID:u", "SUMMARY:UTC call", "DTSTART:20260210T150000Z", "DTEND:20260210T153000Z", "END:VEVENT"]))
            r.append(("ICS UTC times parse", ev.first?.start == iso("2026-02-10T15:00:00Z") && ev.first?.end == iso("2026-02-10T15:30:00Z")))
        }
        // All-day
        do {
            let ev = ICS.parse(ics(["BEGIN:VEVENT", "UID:d", "SUMMARY:Offsite", "DTSTART;VALUE=DATE:20260105", "DTEND;VALUE=DATE:20260106", "END:VEVENT"]))
            let ok = ev.count == 1 && ev[0].allDay && abs(ev[0].end.timeIntervalSince(ev[0].start) - 86400) < 3700
            r.append(("ICS all-day event is flagged and one day long", ok))
        }
        // Weekly BYDAY + COUNT
        do {
            let ev = ICS.parse(ics([
                "BEGIN:VEVENT", "UID:w", "SUMMARY:Standup",
                "DTSTART;TZID=America/Denver:20260105T090000", "DTEND;TZID=America/Denver:20260105T093000",
                "RRULE:FREQ=WEEKLY;BYDAY=MO,WE;COUNT=5", "END:VEVENT",
            ]))
            let occ = ICS.occurrences(of: ev, from: wideFrom, to: wideTo)
            let days = occ.map { localParts($0.start, "America/Denver").day }
            let weekdays = occ.map { localParts($0.start, "America/Denver").weekday }
            r.append(("Weekly Mon/Wed rule with COUNT=5 gives Jan 5, 7, 12, 14, 19", days == [5, 7, 12, 14, 19] && weekdays == [2, 4, 2, 4, 2]))
        }
        // EXDATE
        do {
            let ev = ICS.parse(ics([
                "BEGIN:VEVENT", "UID:x", "SUMMARY:Daily",
                "DTSTART:20260105T160000Z", "DTEND:20260105T163000Z",
                "RRULE:FREQ=DAILY;COUNT=4", "EXDATE:20260106T160000Z", "END:VEVENT",
            ]))
            let occ = ICS.occurrences(of: ev, from: wideFrom, to: wideTo)
            r.append(("EXDATE removes one occurrence", occ.count == 3 && !occ.contains { $0.start == iso("2026-01-06T16:00:00Z") }))
        }
        // DST keeps local wall time
        do {
            let ev = ICS.parse(ics([
                "BEGIN:VEVENT", "UID:dst", "SUMMARY:Daily 9",
                "DTSTART;TZID=America/Denver:20260306T090000", "DTEND;TZID=America/Denver:20260306T100000",
                "RRULE:FREQ=DAILY;COUNT=4", "END:VEVENT",
            ]))
            let occ = ICS.occurrences(of: ev, from: wideFrom, to: wideTo)
            r.append(("Daily rule keeps 9:00 local across the March DST change", occ.count == 4 && occ.allSatisfy { localParts($0.start, "America/Denver").hour == 9 }))
        }
        // UNTIL and window
        do {
            let ev = ICS.parse(ics([
                "BEGIN:VEVENT", "UID:un", "SUMMARY:Weekly",
                "DTSTART:20260105T160000Z", "DTEND:20260105T170000Z",
                "RRULE:FREQ=WEEKLY;UNTIL=20260120T000000Z", "END:VEVENT",
            ]))
            let occ = ICS.occurrences(of: ev, from: wideFrom, to: wideTo)
            let windowed = ICS.occurrences(of: ev, from: iso("2026-01-10T00:00:00Z"), to: iso("2026-01-16T00:00:00Z"))
            r.append(("UNTIL stops the series", occ.count == 3))
            r.append(("Window returns only occurrences inside it", windowed.count == 1 && windowed[0].start == iso("2026-01-12T16:00:00Z")))
        }
        // Override
        do {
            let ev = ICS.parse(ics([
                "BEGIN:VEVENT", "UID:ov", "SUMMARY:Sync", "DTSTART:20260105T160000Z", "DTEND:20260105T170000Z", "RRULE:FREQ=DAILY;COUNT=3", "END:VEVENT",
                "BEGIN:VEVENT", "UID:ov", "SUMMARY:Sync moved", "RECURRENCE-ID:20260106T160000Z", "DTSTART:20260106T200000Z", "DTEND:20260106T210000Z", "END:VEVENT",
            ]))
            let occ = ICS.occurrences(of: ev, from: wideFrom, to: wideTo)
            r.append(("RECURRENCE-ID override replaces that day", occ.count == 3 && occ.contains { $0.title == "Sync moved" && $0.start == iso("2026-01-06T20:00:00Z") } && !occ.contains { $0.start == iso("2026-01-06T16:00:00Z") }))
        }
        // Attendees
        do {
            let ev = ICS.parse(ics([
                "BEGIN:VEVENT", "UID:at", "SUMMARY:Intro", "DTSTART:20260105T160000Z", "DTEND:20260105T170000Z",
                "ATTENDEE;CN=Jane Doe:mailto:Jane@Acme.example", "ATTENDEE;CUTYPE=ROOM;CN=Room 4:mailto:room4@acme.example", "END:VEVENT",
            ]))
            r.append(("Attendees parse and rooms are skipped", ev.first?.attendees == [PrepPerson(name: "Jane Doe", email: "jane@acme.example")]))
        }

        // Action items
        let summary = "## Summary\n- Talked pricing\n\n## Action items\n- Send pricing to Jane\n- [ ] Book demo\n- [x] Share deck\n\n## Decisions\n- Go with plan B"
        let items = PrepLogic.actionItems(in: summary)
        r.append(("Action items: bullets under the heading and open checkboxes, not done ones or other sections", items == ["Book demo", "Send pricing to Jane"] || items == ["Send pricing to Jane", "Book demo"]))

        // Brief
        do {
            let now = iso("2026-03-10T12:00:00Z")
            let event = UnifiedEvent(id: "e", source: "ICS", title: "Acme kickoff", start: now.addingTimeInterval(3600), end: now.addingTimeInterval(7200), allDay: false, joinURL: nil,
                                     attendees: [PrepPerson(name: "Jane Doe", email: "jane@acme.example")], notes: "Goals for Q2\nJoin https://zoom.us/j/1\nBudget review", location: "")
            let past = [
                PrepPastMeeting(id: 1, title: "Acme intro call", date: iso("2026-02-01T12:00:00Z"), people: ["Jane Doe", "Alex Reed"], orgs: ["Acme"], summary: summary),
                PrepPastMeeting(id: 2, title: "Dentist", date: iso("2026-02-02T12:00:00Z"), people: ["Dr Smith"], orgs: [], summary: "- [ ] floss"),
                PrepPastMeeting(id: 3, title: "Acme future", date: iso("2026-04-01T12:00:00Z"), people: ["Jane Doe"], orgs: ["Acme"], summary: "- [ ] never"),
            ]
            let b = PrepLogic.buildBrief(event: event, past: past, now: now)
            r.append(("Brief pulls the earlier call with the same person and company", b.related.count == 1 && b.related[0].title == "Acme intro call"))
            r.append(("Brief lists that call's open action items", Set(b.actionItems.map { $0.text }) == Set(["Book demo", "Send pricing to Jane"])))
            r.append(("Brief agenda keeps agenda lines and drops join links", b.agenda == ["Goals for Q2", "Budget review"]))
            let text = PrepLogic.briefText(event: event, brief: b)
            r.append(("Brief text mentions guest, earlier call and action item", text.contains("Jane Doe") && text.contains("Acme intro call") && text.contains("Book demo")))
            let series = PrepLogic.buildBrief(event: UnifiedEvent(id: "s", source: "ICS", title: "Weekly sync 12/14", start: now, end: now, allDay: false, joinURL: nil, attendees: [], notes: "", location: ""),
                                              past: [PrepPastMeeting(id: 9, title: "Weekly sync 12/7", date: iso("2026-03-01T12:00:00Z"), people: [], orgs: [], summary: "")], now: now)
            r.append(("Brief matches a recurring series by title ignoring dates", series.related.count == 1))
        }

        // Follow-up
        do {
            let jane = PrepPerson(name: "Jane Doe", email: "jane@acme.example")
            let bob = PrepPerson(name: "Bob Stone", email: "bob@acme.example")
            let me = PrepPerson(name: "Alex", email: "alex@example.org")
            let guests = PrepLogic.outsideGuests([jane, bob, me], myDomains: ["example.org"])
            r.append(("Outside guests exclude my domain", guests == [jane, bob]))
            let d = PrepLogic.followUpDraft(meetingTitle: "Acme kickoff", date: iso("2026-03-10T12:00:00Z"), guests: guests, allAttendees: [jane, bob, me], summary: summary, myName: "Alex")
            r.append(("Follow-up draft addresses guests and lists action items", d.to == ["jane@acme.example", "bob@acme.example"] && d.body.hasPrefix("Hi Jane and Bob,") && d.body.contains("Book demo") && d.body.contains("Send pricing to Jane") && d.subject == "Follow-up: Acme kickoff"))
            r.append(("Follow-up recap leaves out the action item section bullets", !d.body.components(separatedBy: "Action items").first!.contains("Send pricing")))
            let url = PrepLogic.mailtoURL(to: ["a@b.example"], subject: "A&B", body: "Line1\nLine2")
            r.append(("mailto URL encodes subject and body", url?.absoluteString.contains("subject=A%26B") == true && url?.absoluteString.hasPrefix("mailto:a@b.example?") == true && url?.absoluteString.contains("%0A") == true))
            let people = [jane, PrepPerson(name: "No Email", email: "")]
            r.append(("Attendee encode and decode round trip", PrepLogic.decodePeople(PrepLogic.encodePeople(people)) == people))
        }

        // Notifications
        do {
            let now = iso("2026-03-10T12:00:00Z")
            func ev(_ title: String, _ offsetMin: Double, allDay: Bool = false) -> UnifiedEvent {
                UnifiedEvent(id: title, source: "ICS", title: title, start: now.addingTimeInterval(offsetMin * 60), end: now.addingTimeInterval((offsetMin + 30) * 60), allDay: allDay, joinURL: nil, attendees: [], notes: "", location: "")
            }
            let plan = PrepLogic.planStartingSoon(events: [ev("Later", 10), ev("Too soon", 3), ev("All day", 60, allDay: true), ev("Far", 60 * 24 * 30)], now: now, leadMinutes: 5)
            r.append(("Notification plan skips past fire times, all-day and far-off events", plan.count == 1 && plan[0].title == "Later" && plan[0].fireDate == now.addingTimeInterval(5 * 60)))
        }

        // Merge
        do {
            let t = iso("2026-03-10T12:00:00Z")
            let a = UnifiedEvent(id: "1", source: "Google", title: "Sync", start: t, end: t.addingTimeInterval(1800), allDay: false, joinURL: nil, attendees: [PrepPerson(name: "Jane", email: "")], notes: "", location: "")
            let b = UnifiedEvent(id: "2", source: "Calendar", title: "sync ", start: t, end: t.addingTimeInterval(1800), allDay: false, joinURL: URL(string: "https://meet.google.com/abc"), attendees: [PrepPerson(name: "Jane", email: "jane@outside.example")], notes: "", location: "")
            let m = PrepLogic.merge([[a], [b]])
            r.append(("Merge dedupes the same meeting and keeps join link and emails", m.count == 1 && m[0].joinURL != nil && m[0].attendees.first?.email == "jane@outside.example"))
        }
        return r
    }
}
