import SwiftUI

struct DealTimelineSection: View {
    @EnvironmentObject private var state: AppState
    let meeting: Meeting
    @State private var selected = ""
    @State private var draft = ""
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
    private func add() {
        guard let folder, callList.contains(where: { $0.id == meeting.id }),
              let new = DealTimeline.confirmedDecision(draft, meetingID: meeting.id) else { return }
        let key = "folder." + folder.id
        var current = FeatureKV.getJSON("decisions", key, as: [ProjectDecision].self) ?? []
        current.append(new)
        FeatureKV.setJSON("decisions", key, current)
        reload()
        if decisions.contains(where: { $0.id == new.id }) { draft = ""; status = "Decision recorded with this call as its source." }
        else { status = "Decision couldn't be saved. Your text is still here." }
    }
    var body: some View {
        if let folder, meeting.status == "done" {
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
                    ForEach(currentDecisions) { d in
                        Text(d.text).textSelection(.enabled)
                        Button("Source call") { state.selectedMeetingId = d.meetingID }.buttonStyle(.link)
                    }
                    TextField("Decision confirmed in this call", text: $draft)
                        .textFieldStyle(.roundedBorder)
                    Button("Record decision", action: add).disabled(DealTimeline.confirmedDecision(draft, meetingID: meeting.id) == nil)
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
