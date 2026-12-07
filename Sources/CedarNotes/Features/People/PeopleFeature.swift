import SwiftUI
import Foundation

// Area "People": People and Companies directory (extracted names + calendar
// attendees), per-person profile pages (calls, notes, open action items, scoped
// chat), merge/rename of duplicates, the About-me profile that steers summaries,
// and a locally computed year in review.

struct PeopleSidebarLink: View {
    var body: some View {
        Button { FeatureNav.shared.route = .people } label: {
            Label("People", systemImage: "person.2")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
    }
}

/// Under an open call's header: the people and companies detected on it.
struct PeopleDetailSection: View {
    let meeting: Meeting
    @State private var open = false
    @State private var people: [String] = []
    @State private var organizations: [String] = []

    var body: some View {
        Group {
            if people.isEmpty && organizations.isEmpty {
                EmptyView()
            } else {
                DisclosureGroup(isExpanded: $open) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(people, id: \.self) { name in row(name, systemImage: "person") }
                        ForEach(organizations, id: \.self) { name in row(name, systemImage: "building.2") }
                    }
                    .padding(.top, 6)
                } label: {
                    Label("People and companies", systemImage: "person.2")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
            }
        }
        .onAppear { load() }
        .onChange(of: meeting.id) { _, _ in load() }
        .onChange(of: meeting.summary) { _, _ in load() }
    }

    private func row(_ name: String, systemImage: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage).foregroundStyle(.secondary)
            Text(name).font(.callout)
            Spacer()
            Button("Open") {
                PeopleNav.shared.selectedName = PeopleStore.canonical(name)
                FeatureNav.shared.route = .people
            }
            .controlSize(.small)
        }
    }

    private func load() {
        let found = Database.shared.entities(meetingId: meeting.id)
        people = found.people
        organizations = found.organizations
    }
}

enum PeopleFeature {
    private nonisolated(unsafe) static var hooked = false

    @MainActor static func start() {
        guard !hooked else { return }
        hooked = true
        // Chain after the Notes guidance hook (FeatureLifecycle starts Notes first):
        // the About-me profile is appended to whatever guidance is already there.
        let previous = Summarizer.guidanceHook
        Summarizer.guidanceHook = { meetingId in
            var g = previous?(meetingId) ?? Summarizer.Guidance()
            let p = PeopleStore.profileGuidance()
            if !p.isEmpty { g.extra = g.extra.isEmpty ? p : g.extra + "\n\n" + p }
            return g
        }
        // Best effort: remember calendar attendee names so the directory knows
        // people before their first recorded call. Uses only the user's own
        // connected Google account; silently skipped when none is connected.
        Task.detached(priority: .utility) {
            var names: [String] = []
            for account in GoogleCalendar.accounts() {
                if let events = try? await GoogleCalendar.events(
                    account: account,
                    from: Date().addingTimeInterval(-180 * 86400),
                    to: Date().addingTimeInterval(90 * 86400)) {
                    names += events.flatMap { $0.attendees }
                }
            }
            if !names.isEmpty { PeopleStore.recordAttendees(names) }
        }
    }

    @MainActor static func meetingFinished(id: Int64) {
        PeopleStore.applyMerges(meetingId: id)
    }
}

/// Headless checks run by `CedarNotes --features-test` in CI. Seeded data only;
/// everything created here is deleted again at the end.
enum PeopleTests {
    @MainActor static func run() -> [(String, Bool)] {
        var r: [(String, Bool)] = []
        let cal = Calendar.current
        func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
            cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: min))!
        }
        let db = Database.shared
        // 2099: no real call can land there, so the year's stats are exactly the seeds.
        let m1 = db.createImportedMeeting(title: "ZZPeopleTest Alpha", appName: "Zoom",
                                          startedAt: date(2099, 3, 4, 10), endedAt: date(2099, 3, 4, 11))
        db.addSegment(meetingId: m1, t: 0, channel: "You", text: "Let's discuss the budget and the roadmap planning")
        db.addSegment(meetingId: m1, t: 60, channel: "Sarah Chen", text: "I will send the updated pricing proposal by Friday")
        db.setSummary(meetingId: m1, summary: "SUMMARY\n- Budget and roadmap discussed\n\nDECISIONS\n- Launch stays in March\n\nACTION ITEMS\n- [Sarah Chen] Send the updated pricing proposal by Friday")
        db.setEntities(meetingId: m1, people: ["Sarah Chen"], organizations: ["Acme Corp ZZ"])
        let m2 = db.createImportedMeeting(title: "ZZPeopleTest Beta", appName: "Meet",
                                          startedAt: date(2099, 3, 4, 14), endedAt: date(2099, 3, 4, 14, 30))
        db.addSegment(meetingId: m2, t: 0, channel: "Others", text: "The vendor contract renewal is on hold")
        db.setEntities(meetingId: m2, people: ["Jonathan Smith"], organizations: ["Acme Corp ZZ"])
        let m3 = db.createImportedMeeting(title: "ZZPeopleTest Gamma", appName: "Zoom",
                                          startedAt: date(2099, 5, 6, 9), endedAt: date(2099, 5, 6, 9, 15))
        db.addSegment(meetingId: m3, t: 0, channel: "Others", text: "Quick sync on hiring")
        db.setEntities(meetingId: m3, people: ["Jon Smith"], organizations: [])

        // 1. Directory aggregation on seeded calls.
        let dir = PeopleStore.directory()
        let sarah = dir.first { $0.name == "Sarah Chen" }
        r.append(("directory aggregates people from seeded calls", sarah?.kind == .person && sarah?.meetingIds.contains(m1) == true))
        let acme = dir.first { $0.name == "Acme Corp ZZ" }
        r.append(("directory aggregates companies with both calls", acme?.kind == .company && Set(acme?.meetingIds ?? []) == Set([m1, m2])))

        // 2. Merge keeps all calls.
        PeopleStore.merge(alias: "Jon Smith", into: "Jonathan Smith")
        let dir2 = PeopleStore.directory()
        let jon = dir2.first { $0.name == "Jonathan Smith" }
        r.append(("merge keeps all calls", jon.map { Set($0.meetingIds).isSuperset(of: [m2, m3]) } == true))
        r.append(("merged alias no longer a separate entry", dir2.first { $0.name == "Jon Smith" } == nil && (jon?.aliases.contains("Jon Smith") == true)))

        // 3. Stats match the seeded data.
        let stats = PeopleStats.compute(year: 2099)
        r.append(("stats call count", stats.callCount == 3))
        r.append(("stats total minutes", stats.totalMinutes == 105))
        r.append(("stats busiest day", stats.busiestDay == "2099-03-04" && stats.busiestDayCalls == 2))
        r.append(("stats top people reflect the merge", stats.topPeople.contains { $0.name == "Jonathan Smith" && $0.calls == 2 }))

        // Open action items found for a person.
        if let sarah2 = PeopleStore.directory().first(where: { $0.name == "Sarah Chen" }) {
            let items = PeopleStore.actionItems(for: sarah2, meetings: db.meetings())
            r.append(("open action items found for person", items.count == 1 && items[0].text.contains("pricing proposal")))
        } else {
            r.append(("open action items found for person", false))
        }

        // 4. Profile text appears in the summary prompt.
        PeopleStore.setProfile(PeopleProfile(role: "ZZ Test Role", company: "", glossary: "CedarBench", style: "concise", length: "short"))
        let guidanceText = PeopleStore.profileGuidance()
        r.append(("profile guidance mentions role and glossary", guidanceText.contains("ZZ Test Role") && guidanceText.contains("CedarBench")))
        PeopleFeature.start()
        let g = Summarizer.guidanceHook?(nil) ?? Summarizer.Guidance()
        Summarizer.activeGuidance = g
        r.append(("profile text appears in the summary prompt", Summarizer.promptInstructions.contains("ZZ Test Role")))
        Summarizer.activeGuidance = Summarizer.Guidance()
        PeopleStore.setProfile(PeopleProfile())
        r.append(("empty profile adds no guidance", PeopleStore.profileGuidance().isEmpty))

        // Scoped transcript for per-person chat.
        let scoped = PeopleStore.scopedTranscript(meetingIds: [m1])
        r.append(("scoped transcript carries the call's lines and header", scoped.contains("pricing proposal") && scoped.contains("ZZPeopleTest Alpha")))

        // Canonical resolution survives chains and loops.
        FeatureKV.set(PeopleStore.area, "merge.loop a", "loop b")
        FeatureKV.set(PeopleStore.area, "merge.loop b", "loop a")
        r.append(("merge loop resolves safely", PeopleStore.canonical("loop a") == "loop a" || PeopleStore.canonical("loop a") == "loop b"))
        FeatureKV.delete(PeopleStore.area, "merge.loop a")
        FeatureKV.delete(PeopleStore.area, "merge.loop b")

        // Cleanup: unmerge and remove the seeded calls entirely.
        PeopleStore.unmerge(alias: "Jon Smith")
        for id in [m1, m2, m3] { db.deleteMeeting(id: id) }
        return r
    }
}
