import SwiftUI
import AppKit

// Area "Prep" (branch feature/calendar-prep): upcoming meetings from Apple
// Calendar, ICS links and Google; Join & Record; notifications; pre-meeting
// briefs built on this Mac; follow-up email drafts opened in Mail.

struct PrepSidebarLink: View {
    var body: some View {
        Button {
            FeatureNav.shared.route = .prep
        } label: {
            Label("Calendar & Prep", systemImage: "calendar")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }
}

struct PrepRouteView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var model = PrepModel.shared
    @State private var newURL = ""
    @State private var appleStatus = AppleCalendarSource.statusText
    @State private var urls = PrepSettings.icsURLs
    @State private var useApple = PrepSettings.useAppleCalendar
    @State private var notifySoon = PrepSettings.notifyStartingSoon
    @State private var notifyReady = PrepSettings.notifyNotesReady
    @State private var lead = PrepSettings.leadMinutes
    @State private var domains = PrepSettings.myDomains
    @State private var myName = PrepSettings.myName

    private var days: [(day: Date, events: [UnifiedEvent])] {
        let cal = Calendar.current
        let timed = model.events.filter { !$0.allDay && $0.end > Date() }
        let grouped = Dictionary(grouping: timed) { cal.startOfDay(for: $0.start) }
        return grouped.keys.sorted().map { (day: $0, events: grouped[$0] ?? []) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Calendar & Prep").font(.title2.weight(.semibold))
                    Spacer()
                    if model.refreshing { ProgressView().controlSize(.small) }
                    Button("Refresh") { model.refresh() }
                }
                if !model.lastError.isEmpty {
                    Text(model.lastError).font(.caption).foregroundStyle(.orange)
                }
                if days.isEmpty {
                    Text("No upcoming meetings in the next 7 days. Connect a calendar below.")
                        .foregroundStyle(.secondary)
                }
                ForEach(days, id: \.day) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(Self.dayTitle(group.day)).font(.headline)
                        ForEach(group.events) { event in
                            PrepEventRow(event: event)
                        }
                    }
                }
                Divider()
                settings
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { model.start(); model.refresh() }
    }

    static func dayTitle(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return "Today" }
        if Calendar.current.isDateInTomorrow(d) { return "Tomorrow" }
        let f = DateFormatter()
        f.dateFormat = "EEEE, MMM d"
        return f.string(from: d)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Calendars").font(.headline)
            HStack {
                Toggle("Apple Calendar (Outlook, Exchange, iCloud, Google accounts added in macOS)", isOn: $useApple)
                    .onChange(of: useApple) { _, on in
                        PrepSettings.useAppleCalendar = on
                        if on && !AppleCalendarSource.isAuthorized {
                            AppleCalendarSource.requestAccess { _ in
                                appleStatus = AppleCalendarSource.statusText
                                model.refresh()
                            }
                        } else { model.refresh() }
                    }
            }
            Text(appleStatus).font(.caption).foregroundStyle(.secondary)
            Text("Google Calendar is connected from the menu bar and is included automatically.")
                .font(.caption).foregroundStyle(.secondary)

            Text("Calendar links (ICS / webcal)").font(.subheadline.weight(.semibold))
            ForEach(urls, id: \.self) { u in
                HStack {
                    Text(u).font(.caption).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Remove") {
                        urls.removeAll { $0 == u }
                        PrepSettings.icsURLs = urls
                        model.refresh()
                    }
                }
            }
            HStack {
                TextField("https://... or webcal://...", text: $newURL).textFieldStyle(.roundedBorder)
                Button("Add") {
                    let t = newURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard ICSSubscriptions.normalizedURL(t) != nil, !urls.contains(t) else { return }
                    urls.append(t)
                    PrepSettings.icsURLs = urls
                    newURL = ""
                    model.refresh()
                }
            }

            Text("Notifications").font(.headline).padding(.top, 6)
            Toggle("Meeting starting soon", isOn: $notifySoon)
                .onChange(of: notifySoon) { _, on in
                    PrepSettings.notifyStartingSoon = on
                    if on { PrepNotifier.requestPermission() }
                    model.scheduleNotifications()
                }
            Picker("Remind me", selection: $lead) {
                Text("1 minute before").tag(1)
                Text("5 minutes before").tag(5)
                Text("10 minutes before").tag(10)
                Text("15 minutes before").tag(15)
            }
            .frame(maxWidth: 260)
            .onChange(of: lead) { _, v in
                PrepSettings.leadMinutes = v
                model.scheduleNotifications()
            }
            Toggle("Notes ready", isOn: $notifyReady)
                .onChange(of: notifyReady) { _, on in
                    PrepSettings.notifyNotesReady = on
                    if on { PrepNotifier.requestPermission() }
                }

            Text("Follow-up emails").font(.headline).padding(.top, 6)
            HStack {
                Text("Your name").frame(width: 130, alignment: .leading)
                TextField("Signs the draft", text: $myName).textFieldStyle(.roundedBorder)
                    .onChange(of: myName) { _, v in PrepSettings.myName = v }
                FollowUpVoiceEditor()
            }
            HStack {
                Text("Your email domains").frame(width: 130, alignment: .leading)
                TextField("mycompany.com, other.com", text: $domains).textFieldStyle(.roundedBorder)
                    .onChange(of: domains) { _, v in PrepSettings.myDomains = v }
            }
            Text("Guests outside these domains get a draft that opens in Mail. CedarNotes never sends email itself.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct PrepEventRow: View {
    @EnvironmentObject private var state: AppState
    let event: UnifiedEvent
    @State private var briefText: String = ""
    @State private var showBrief = false

    var timeText: String {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f.string(from: event.start) + " - " + f.string(from: event.end)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title).font(.body.weight(.medium))
                    HStack(spacing: 8) {
                        Text(timeText)
                        Text(event.source)
                        if !event.attendees.isEmpty { Text("\(event.attendees.count) guests") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(showBrief ? "Hide prep" : "Prep") {
                    if !showBrief && briefText.isEmpty { briefText = PrepModel.shared.brief(for: event) }
                    showBrief.toggle()
                }
                Button(event.joinURL != nil ? "Join & Record" : "Record") {
                    state.joinAndRecord(PrepModel.calendarEvent(event))
                }
                .buttonStyle(.borderedProminent)
                .tint(CedarTheme.accent)
            }
            if showBrief {
                Text(briefText)
                    .font(.callout)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(CedarTheme.accentSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

/// Section under an open call: draft a follow-up when outside guests were invited.
struct PrepDetailSection: View {
    let meeting: Meeting
    @State private var message = ""

    private var guests: [PrepPerson] {
        guard let link = PrepStore.link(meetingId: meeting.id) else { return [] }
        return PrepLogic.outsideGuests(link.attendees, myDomains: PrepSettings.domainList)
    }

    private func draft() -> PrepLogic.FollowUp? {
        guard let link = PrepStore.link(meetingId: meeting.id) else { return nil }
        let g = PrepLogic.outsideGuests(link.attendees, myDomains: PrepSettings.domainList)
        if g.isEmpty { return nil }
        let base = PrepLogic.followUpDraft(meetingTitle: meeting.title, date: meeting.startedAt, guests: g,
                                           allAttendees: link.attendees, summary: meeting.summary, myName: PrepSettings.myName)
        return FollowUpPlus.apply(FollowUpVoice.load(), to: base, myName: PrepSettings.myName)
    }

    var body: some View {
        if meeting.status == "done", !meeting.summary.isEmpty, !guests.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "envelope")
                    Text("Follow-up for \(guests.count) outside guest\(guests.count == 1 ? "" : "s")")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Draft in Mail") {
                        if let d = draft(), let url = PrepLogic.mailtoURL(to: d.to, subject: d.subject, body: d.body) {
                            NSWorkspace.shared.open(url)
                            message = "Draft opened in Mail. Nothing was sent."
                        }
                    }
                    Button("Copy") {
                        if let d = draft() {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("To: " + d.to.joined(separator: ", ") + "\nSubject: " + d.subject + "\n\n" + d.body, forType: .string)
                            message = "Draft copied."
                        }
                    }
                }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(12)
            .background(CedarTheme.accentSoft)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
        }
    }
}

enum PrepFeature {
    @MainActor static func start() {
        PrepModel.shared.start()
        if PrepSettings.notifyStartingSoon || PrepSettings.notifyNotesReady { PrepNotifier.requestPermission() }
    }
    @MainActor static func meetingFinished(id: Int64) {
        PrepModel.shared.linkMeeting(id: id)
        PrepModel.shared.watchForNotes(id: id)
    }
}
