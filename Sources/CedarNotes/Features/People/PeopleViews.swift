import SwiftUI
import Foundation

/// Selection shared between the meeting detail section and the People pane.
@MainActor
final class PeopleNav: ObservableObject {
    static let shared = PeopleNav()
    @Published var selectedName: String?
}

/// Full-pane screen: directory on the left, person/company profile, About me,
/// or year in review on the right.
struct PeopleRouteView: View {
    @ObservedObject private var nav = PeopleNav.shared
    @State private var entries: [PeopleEntry] = []
    @State private var filter = ""
    @State private var pane: Pane = .none

    private enum Pane: Hashable { case none, person, aboutMe, year }

    private var filtered: [PeopleEntry] {
        let f = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !f.isEmpty else { return entries }
        return entries.filter { $0.name.lowercased().contains(f) || $0.aliases.contains { $0.lowercased().contains(f) } }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button("About me") { pane = .aboutMe }
                        .controlSize(.small)
                    Button("Year in review") { pane = .year }
                        .controlSize(.small)
                }
                TextField("Search people and companies", text: $filter)
                    .textFieldStyle(.roundedBorder)
                List(selection: Binding(
                    get: { nav.selectedName },
                    set: { if let n = $0 { nav.selectedName = n; pane = .person } }
                )) {
                    Section("People") {
                        ForEach(filtered.filter { $0.kind == .person }) { e in row(e) }
                    }
                    Section("Companies") {
                        ForEach(filtered.filter { $0.kind == .company }) { e in row(e) }
                    }
                }
            }
            .padding(12)
            .frame(width: 300)
            Divider()
            switch pane {
            case .none:
                Text("Pick a person or company, or open About me.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .aboutMe:
                AboutMeView()
            case .year:
                YearInReviewView()
            case .person:
                if let name = nav.selectedName, let entry = entries.first(where: { $0.name == name }) {
                    PersonProfileView(entry: entry, entries: entries, onChange: reload)
                        .id(entry.id)
                } else {
                    Text("No longer in the directory.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onAppear {
            reload()
            if nav.selectedName != nil, pane == .none { pane = .person }
        }
    }

    @ViewBuilder private func row(_ e: PeopleEntry) -> some View {
        HStack(spacing: 8) {
            SpeakerAvatar(name: e.name, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(e.name).font(.callout)
                Text(e.fromCalendarOnly
                     ? "from calendar"
                     : "\(e.meetingIds.count) call\(e.meetingIds.count == 1 ? "" : "s")")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .tag(e.name)
    }

    private func reload() { entries = PeopleStore.directory() }
}

/// Profile page for one person or company: calls, notes, open action items,
/// merge/rename, and a chat scoped to their calls.
struct PersonProfileView: View {
    let entry: PeopleEntry
    let entries: [PeopleEntry]
    let onChange: () -> Void

    @State private var meetings: [Meeting] = []
    @State private var mergeChoice = ""
    @State private var question = ""
    @State private var answer = ""
    @State private var asking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    SpeakerAvatar(name: entry.name, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name).font(.title3.weight(.semibold))
                        Text(entry.kind == .company ? "Company" : "Person")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                if !entry.aliases.isEmpty {
                    HStack(spacing: 6) {
                        Text("Also seen as: " + entry.aliases.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(entry.aliases, id: \.self) { a in
                            Button("Split off \(a)") {
                                PeopleStore.unmerge(alias: a); onChange()
                            }
                            .controlSize(.mini)
                        }
                    }
                }
                HStack(spacing: 8) {
                    Picker("Merge into", selection: $mergeChoice) {
                        Text("Choose a name").tag("")
                        ForEach(entries.filter { $0.name != entry.name }) { e in
                            Text(e.name).tag(e.name)
                        }
                    }
                    .frame(maxWidth: 240)
                    Button("Merge") {
                        guard !mergeChoice.isEmpty else { return }
                        PeopleStore.merge(alias: entry.name, into: mergeChoice)
                        PeopleNav.shared.selectedName = PeopleStore.canonical(entry.name)
                        mergeChoice = ""
                        onChange()
                    }
                    .controlSize(.small)
                    .disabled(mergeChoice.isEmpty)
                }

                let items = PeopleStore.actionItems(for: entry, meetings: meetings)
                if !items.isEmpty {
                    Text("Open action items").font(.headline)
                    ForEach(items) { item in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "circle").font(.caption2).padding(.top, 3)
                            Text(item.text).font(.callout)
                        }
                    }
                }

                Text("Calls").font(.headline)
                if meetings.isEmpty {
                    Text("No calls yet" + (entry.fromCalendarOnly ? " - known from calendar invites." : "."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(meetings) { m in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.title.isEmpty ? "Untitled call" : m.title).font(.callout.weight(.medium))
                        Text(m.startedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                        let note = NotesStore.notes(meetingId: m.id)
                        if !note.isEmpty {
                            Text(note.components(separatedBy: "\n").first ?? "")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }

                Divider()
                Text("Ask about \(entry.name)").font(.headline)
                Text("Answers come from the transcripts of their calls, on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("Question", text: $question)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { ask() }
                    Button(asking ? "Asking..." : "Ask") { ask() }
                        .disabled(asking || question.trimmingCharacters(in: .whitespaces).isEmpty || meetings.isEmpty)
                }
                if !answer.isEmpty {
                    Text(answer)
                        .font(.callout)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(CedarTheme.accentSoft, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(16)
        }
        .onAppear {
            let wanted = Set(entry.meetingIds)
            meetings = Database.shared.meetings().filter { wanted.contains($0.id) }
        }
    }

    private func ask() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        asking = true
        answer = ""
        let transcript = PeopleStore.scopedTranscript(meetingIds: entry.meetingIds)
        Task {
            let outcome = await AskEngine.answer(question: q, transcript: transcript)
            await MainActor.run {
                switch outcome {
                case .text(let text, let engine): answer = text + "\n\n(" + engine + ")"
                case .unavailable(let why): answer = why
                }
                asking = false
            }
        }
    }
}

/// About me: role, company, glossary, and preferred summary style. Feeds every summary.
struct AboutMeView: View {
    @State private var profile = PeopleStore.profile()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("About me").font(.title3.weight(.semibold))
                Text("CedarNotes adds this to every summary so notes fit how you work. It never leaves your Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Role") {
                    TextField("e.g. Founder, CFO, Sales lead", text: $profile.role)
                        .textFieldStyle(.roundedBorder)
                }
                LabeledContent("Company") {
                    TextField("e.g. CedarBench Partners", text: $profile.company)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Glossary (names and jargon to spell exactly)").font(.callout)
                    TextEditor(text: $profile.glossary)
                        .font(.callout)
                        .frame(minHeight: 70, maxHeight: 120)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                }
                HStack(spacing: 16) {
                    Picker("Summary style", selection: $profile.style) {
                        Text("Concise").tag("concise")
                        Text("Detailed").tag("detailed")
                        Text("Bullets only").tag("bullets")
                    }
                    .frame(maxWidth: 260)
                    Picker("Summary length", selection: $profile.length) {
                        Text("Short").tag("short")
                        Text("Medium").tag("medium")
                        Text("Long").tag("long")
                    }
                    .frame(maxWidth: 220)
                }
                let guidance = PeopleStore.guidance(for: profile)
                if !guidance.isEmpty {
                    Text("What the summarizer sees").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(guidance)
                        .font(.caption)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(CedarTheme.accentSoft, in: RoundedRectangle(cornerRadius: 8))
                }
                Spacer(minLength: 0)
            }
            .padding(16)
        }
        .onChange(of: profile) { _, p in PeopleStore.setProfile(p) }
    }
}

/// Year in review: calls, hours, top people and topics, busiest day. All local.
struct YearInReviewView: View {
    @State private var years: [Int] = []
    @State private var year = 0
    @State private var stats: YearInReview?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Year in review").font(.title3.weight(.semibold))
                    Spacer()
                    Picker("Year", selection: $year) {
                        ForEach(years, id: \.self) { Text(String($0)).tag($0) }
                    }
                    .frame(width: 120)
                }
                if let s = stats {
                    if s.callCount == 0 {
                        Text("No calls in \(year).").foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 16) {
                            statBox("Calls", "\(s.callCount)")
                            statBox("Hours", String(format: "%.1f", Double(s.totalMinutes) / 60.0))
                            statBox("Longest call", "\(s.longestCallMinutes) min")
                        }
                        if !s.busiestDay.isEmpty {
                            Text("Busiest day: \(s.busiestDay) (\(s.busiestDayCalls) calls)").font(.callout)
                        }
                        if !s.topPeople.isEmpty {
                            Text("Top people").font(.headline)
                            ForEach(Array(s.topPeople.enumerated()), id: \.offset) { _, p in
                                HStack {
                                    Text(p.name).font(.callout)
                                    Spacer()
                                    Text("\(p.calls) call\(p.calls == 1 ? "" : "s")")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        if !s.topTopics.isEmpty {
                            Text("Top topics").font(.headline)
                            Text(s.topTopics.map { $0.word }.joined(separator: ", "))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(16)
        }
        .onAppear {
            years = PeopleStats.yearsPresent()
            if years.isEmpty { years = [Calendar.current.component(.year, from: Date())] }
            year = years.first ?? year
            stats = PeopleStats.compute(year: year)
        }
        .onChange(of: year) { _, y in stats = PeopleStats.compute(year: y) }
    }

    private func statBox(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.semibold))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(CedarTheme.accentSoft, in: RoundedRectangle(cornerRadius: 8))
    }
}
