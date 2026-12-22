import SwiftUI

struct DealTimelineSection: View {
    @EnvironmentObject private var state: AppState
    let meeting: Meeting
    @State private var selected = ""
    @State private var drafts = ProjectDecisionDrafts()
    @State private var decisions: [ProjectDecision] = []
    @State private var status = ""

    private var folders: [LibraryFolder] {
        let memberships = LibraryStore.folderIds(of: meeting.id)
        return LibraryStore.folders().filter { memberships.contains($0.id) && $0.name.hasPrefix("Deal: ") }
    }
    private var folder: LibraryFolder? { folders.first { $0.id == selected } ?? folders.first }
    private var callList: [DealTimeline.Call] {
        guard let folder else { return [] }
        return DealTimeline.calls(state.meetings, members: LibraryStore.meetingIds(in: folder.id))
    }
    private var currentDecisions: [ProjectDecision] {
        let ids = Set(callList.map(\.id))
        return decisions.filter { ids.contains($0.meetingID) }.sorted { $0.createdAt > $1.createdAt }
    }
    private var currentCommitments: [Commitment] {
        let ids = Set(callList.map(\.id))
        return Commitments.all().filter { ids.contains($0.meetingId) && !$0.dismissed && !$0.done }
            .sorted { ($0.due ?? .distantFuture, $0.id) < ($1.due ?? .distantFuture, $1.id) }
    }
    private func reload() {
        decisions = folder.flatMap { FeatureKV.getJSON("decisions", "folder." + $0.id, as: [ProjectDecision].self) } ?? []
    }
    private func draft<T>(_ scope: ProjectDecisionDrafts.Scope,
                          _ field: WritableKeyPath<ProjectDecisionDrafts.Input, T>) -> Binding<T> {
        Binding(get: { drafts[scope][keyPath: field] }, set: { drafts[scope][keyPath: field] = $0 })
    }
    private func add(in scope: ProjectDecisionDrafts.Scope) {
        guard folder?.id == scope.folderID, meeting.id == scope.meetingID else { return }
        let members = LibraryStore.meetingIds(in: scope.folderID)
        let eligible = Set(DealTimeline.calls(state.meetings, members: members).map(\.id))
        let key = "folder." + scope.folderID
        var current = FeatureKV.getJSON("decisions", key, as: [ProjectDecision].self) ?? []
        let input = drafts[scope]
        guard let new = DealTimeline.confirmedDecision(input.text, meetingID: scope.meetingID,
                                                      reason: input.reason, supersedes: input.supersedes,
                                                      prior: current, permittedSourceIDs: eligible) else {
            status = "This decision could not be saved for the selected deal. Check the source call and prior decision. Your draft is still here."
            return
        }
        current.append(new)
        FeatureKV.setJSON("decisions", key, current)
        reload()
        if decisions.contains(where: { $0.id == new.id }) {
            drafts.clear(scope)
            status = "Decision recorded with this call as its source."
        } else {
            status = "Decision couldn't be saved. Your draft is still here."
        }
    }
    var body: some View {
        if let folder, meeting.status == "done" {
            let scope = ProjectDecisionDrafts.Scope(folderID: folder.id, meetingID: meeting.id)
            let prior = currentDecisions
            let replaced = Set(prior.compactMap(\.supersedes))
            let selectable = prior.filter { !replaced.contains($0.id) }
            DisclosureGroup("Diligence timeline and decisions") {
                VStack(alignment: .leading, spacing: 8) {
                    if folders.count > 1 {
                        Picker("Deal", selection: Binding(get: { folder.id }, set: { selected = $0 })) {
                            ForEach(folders) { Text($0.name).tag($0.id) }
                        }
                    }
                    Text(folder.name).font(.subheadline.weight(.semibold))
                    ForEach(callList) { call in
                        Button { state.selectedMeetingId = call.id } label: {
                            Label(call.title, systemImage: "doc.text")
                        }.buttonStyle(.link)
                        Text(call.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                        if !call.summary.isEmpty { Text(call.summary).lineLimit(2).font(.caption) }
                    }
                    Divider()
                    Text("Confirmed decisions").font(.subheadline.weight(.semibold))
                    if currentDecisions.isEmpty { Text("No decisions recorded yet.").foregroundStyle(.secondary) }
                    ForEach(prior) { d in
                        Text(d.text).textSelection(.enabled)
                        if let why = d.reason { Text("Reason: \(why)").font(.caption).foregroundStyle(.secondary) }
                        if replaced.contains(d.id) { Text("Superseded").font(.caption).foregroundStyle(.secondary) }
                        if let replaces = d.supersedes, let earlier = prior.first(where: { $0.id == replaces }) {
                            Button("Previous decision's source call") { state.selectedMeetingId = earlier.meetingID }.buttonStyle(.link)
                        }
                        Button("Source call") { state.selectedMeetingId = d.meetingID }.buttonStyle(.link)
                    }
                    TextField("Decision confirmed in this call", text: draft(scope, \.text))
                        .textFieldStyle(.roundedBorder)
                    TextField("Reason (optional)", text: draft(scope, \.reason))
                        .textFieldStyle(.roundedBorder)
                    if !selectable.isEmpty || drafts[scope].supersedes != nil {
                        Picker("Replaces", selection: draft(scope, \.supersedes)) {
                            Text("No prior decision").tag(UUID?.none)
                            ForEach(selectable) { decision in Text(decision.text).tag(Optional(decision.id)) }
                        }
                    }
                    Button(drafts[scope].supersedes == nil ? "Record decision" : "Record replacement", action: { add(in: scope) })
                        .disabled(drafts[scope].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
                    if !currentCommitments.isEmpty {
                        Divider()
                        Text("Open commitments across this deal").font(.subheadline.weight(.semibold))
                        ForEach(currentCommitments) { c in
                            Button { state.selectedMeetingId = c.meetingId } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(c.owner): \(c.text)")
                                    Text(c.meetingTitle + (c.due.map { " · " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }.padding(.top, 6)
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .onAppear(perform: reload)
            .onChange(of: folder.id) { _, _ in reload(); status = "" }
            .onChange(of: meeting.id) { _, _ in reload(); status = "" }
        }
    }
}
