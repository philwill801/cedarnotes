import SwiftUI

struct LibrarySidebarLink: View {
    @ObservedObject private var lib = LibraryState.shared
    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Button("All calls") { lib.activeFolder = nil }
                Button("Pinned") { lib.activeFolder = LibraryStore.pinnedId }
                let fs = LibraryStore.folders()
                if !fs.isEmpty { Divider() }
                ForEach(fs) { f in Button(f.name) { lib.activeFolder = f.id } }
            } label: {
                Label(currentName, systemImage: "folder").font(.callout)
            }
            .menuStyle(.borderlessButton)
            Spacer()
            Button { FeatureNav.shared.route = .library } label: { Image(systemName: "gearshape") }
                .buttonStyle(.plain)
                .help("Folders, trash, search and retention")
        }
    }
    private var currentName: String {
        guard let id = lib.activeFolder else { return "All calls" }
        if id == LibraryStore.pinnedId { return "Pinned" }
        return LibraryStore.folders().first { $0.id == id }?.name ?? "All calls"
    }
}

/// Right-click menu on a call in the sidebar.
struct LibraryContextMenu: View {
    let meeting: Meeting
    @EnvironmentObject private var state: AppState
    var body: some View {
        let pinned = LibraryStore.isPinned(meeting.id)
        Button(pinned ? "Unpin" : "Pin") {
            if pinned { LibraryStore.remove(meetingId: meeting.id, from: LibraryStore.pinnedId) }
            else { LibraryStore.add(meetingId: meeting.id, to: LibraryStore.pinnedId) }
            LibraryState.shared.tick += 1
        }
        Menu("Folders") {
            let member = LibraryStore.folderIds(of: meeting.id)
            ForEach(LibraryStore.folders()) { f in
                Button((member.contains(f.id) ? "Remove from " : "Add to ") + f.name) {
                    if member.contains(f.id) { LibraryStore.remove(meetingId: meeting.id, from: f.id) }
                    else { LibraryStore.add(meetingId: meeting.id, to: f.id) }
                    LibraryState.shared.tick += 1
                }
            }
        }
        Divider()
        Button("Move to Trash", role: .destructive) { state.delete(meetingId: meeting.id) }
        Button("Delete…", role: .destructive) { CallEraser.confirmAndErase(meeting, state: state) }
    }
}

struct LibraryRouteView: View {
    @EnvironmentObject private var state: AppState
    @State private var folders: [LibraryFolder] = []
    @State private var trashed: [(Meeting, Date)] = []
    @State private var newFolder = ""
    @State private var days = LibraryStore.retentionDays
    @State private var query = ""
    @State private var results: [LibraryStore.Result] = []
    @State private var searchFolder = ""
    @State private var lastDays = 0
    @State private var message = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Group {
                    Text("Search everything").font(.headline)
                    HStack {
                        TextField("Title, summary, notes or transcript", text: $query).textFieldStyle(.roundedBorder)
                            .onSubmit { runSearch() }
                        Button("Search") { runSearch() }
                    }
                    HStack {
                        Picker("Folder", selection: $searchFolder) {
                            Text("Any folder").tag("")
                            Text("Pinned").tag(LibraryStore.pinnedId)
                            ForEach(folders) { Text($0.name).tag($0.id) }
                        }.frame(maxWidth: 260)
                        Picker("When", selection: $lastDays) {
                            Text("Any time").tag(0); Text("Last 7 days").tag(7); Text("Last 30 days").tag(30); Text("Last 90 days").tag(90)
                        }.frame(maxWidth: 220)
                    }
                    ForEach(results) { r in
                        Button {
                            state.selectedMeetingId = r.id; FeatureNav.shared.route = nil
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(r.title).font(.subheadline.weight(.medium))
                                Text(r.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                    }
                }
                Divider()
                Group {
                    Text("Folders").font(.headline)
                    HStack {
                        TextField("New folder name", text: $newFolder).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                        Button("Create") {
                            let n = newFolder.trimmingCharacters(in: .whitespaces)
                            if !n.isEmpty { LibraryStore.createFolder(name: n); newFolder = ""; reload() }
                        }
                    }
                    ForEach(folders) { f in
                        HStack {
                            Image(systemName: "folder")
                            Text(f.name)
                            Text("\(LibraryStore.meetingIds(in: f.id).count) calls").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Show") { LibraryState.shared.activeFolder = f.id; FeatureNav.shared.route = nil }.controlSize(.small)
                            Button("Delete", role: .destructive) {
                                LibraryStore.deleteFolder(id: f.id)
                                if LibraryState.shared.activeFolder == f.id { LibraryState.shared.activeFolder = nil }
                                reload()
                            }.controlSize(.small)
                        }
                    }
                    Text("Right-click a call in the list to pin it or add it to folders.").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                Group {
                    Text("Trash").font(.headline)
                    if trashed.isEmpty { Text("Trash is empty. Deleted calls stay here for 30 days.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(trashed, id: \.0.id) { m, at in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(m.title).font(.subheadline)
                                Text("Deleted \(at.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restore") { LibraryStore.restore(id: m.id); state.reloadMeetings(); reload() }.controlSize(.small)
                            Button("Delete forever", role: .destructive) { CallEraser.erase(id: m.id); reload() }.controlSize(.small)
                        }
                    }
                }
                Divider()
                Group {
                    Text("Auto-delete old transcripts").font(.headline)
                    Picker("Keep transcripts and audio for", selection: $days) {
                        Text("Forever (off)").tag(0); Text("30 days").tag(30); Text("90 days").tag(90); Text("1 year").tag(365)
                    }
                    .frame(maxWidth: 360)
                    .onChange(of: days) { _, v in LibraryStore.retentionDays = v }
                    Text("Summaries and titles stay. Runs when the app starts.").font(.caption).foregroundStyle(.secondary)
                }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(20)
        }
        .onAppear { reload() }
    }

    private func reload() {
        folders = LibraryStore.folders()
        trashed = Database.shared.trashedMeetings()
        days = LibraryStore.retentionDays
    }

    private func runSearch() {
        results = LibraryStore.search(query, in: state.meetings,
                                      folderId: searchFolder.isEmpty ? nil : searchFolder,
                                      lastDays: lastDays == 0 ? nil : lastDays,
                                      transcriptFor: { Database.shared.transcript(meetingId: $0) },
                                      notesFor: { NotesStore.notes(meetingId: $0) })
        if results.isEmpty { message = "No matches." } else { message = "" }
    }
}

/// Under an open call: copy or delete part of the transcript, redact sensitive info.
struct LibraryDetailSection: View {
    let meeting: Meeting
    @EnvironmentObject private var state: AppState
    @State private var open = false
    @State private var fromText = "0"
    @State private var toText = ""
    @State private var note = ""
    @State private var confirmRedact = false
    @State private var confirmDelete = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("From (minutes)"); TextField("0", text: $fromText).frame(width: 60)
                    Text("to"); TextField("end", text: $toText).frame(width: 60)
                    Button("Copy range") { copyRange() }.controlSize(.small)
                    Button("Delete range", role: .destructive) { confirmDelete = true }.controlSize(.small)
                }
                HStack {
                    Button("Redact emails, phones, card and SSN numbers") { confirmRedact = true }.controlSize(.small)
                    Button(LibraryStore.isPinned(meeting.id) ? "Unpin" : "Pin") {
                        if LibraryStore.isPinned(meeting.id) { LibraryStore.remove(meetingId: meeting.id, from: LibraryStore.pinnedId) }
                        else { LibraryStore.add(meetingId: meeting.id, to: LibraryStore.pinnedId) }
                        LibraryState.shared.tick += 1
                    }.controlSize(.small)
                }
                if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.top, 6)
        } label: {
            Label("Transcript tools", systemImage: "scissors").font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .alert("Redact sensitive info?", isPresented: $confirmRedact) {
            Button("Redact", role: .destructive) { Redactor.redactMeeting(id: meeting.id); state.reloadMeetings(); note = "Redacted." }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This rewrites the transcript and summary and cannot be undone.") }
        .alert("Delete this part of the transcript?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { deleteRange() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This cannot be undone.") }
    }

    private func range() -> [Segment] {
        let from = (Double(fromText) ?? 0) * 60
        let to = Double(toText).map { $0 * 60 } ?? .greatestFiniteMagnitude
        return Database.shared.segments(meetingId: meeting.id).filter { $0.t >= from && $0.t <= to }
    }
    private func copyRange() {
        let segs = range()
        let text = segs.map { "[\(Database.formatClock($0.t))] \($0.channel): \($0.text)" }.joined(separator: "\n")
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        note = "Copied \(segs.count) lines."
    }
    private func deleteRange() {
        let segs = range()
        for s in segs { Database.shared.deleteSegment(id: s.id) }
        note = "Deleted \(segs.count) lines."
        state.reloadMeetings()
    }
}

enum LibraryFeature {
    @MainActor static func start() {
        LibraryStore.purgeExpiredTrash()
        LibraryStore.applyRetention()
    }
    @MainActor static func meetingFinished(id: Int64) {}
}

enum LibraryTests {
    @MainActor static func run() -> [(String, Bool)] {
        var r: [(String, Bool)] = []
        let f = LibraryStore.createFolder(name: "ZZ test folder")
        r.append(("folder created", LibraryStore.folders().contains { $0.id == f.id }))
        let mid = Database.shared.createImportedMeeting(title: "ZZ library test call", appName: "Zoom", startedAt: Date(), endedAt: Date())
        LibraryStore.add(meetingId: mid, to: f.id)
        r.append(("folder membership", LibraryStore.meetingIds(in: f.id).contains(mid) && LibraryStore.folderIds(of: mid).contains(f.id)))
        LibraryStore.renameFolder(id: f.id, to: "ZZ renamed")
        r.append(("folder renamed", LibraryStore.folders().first { $0.id == f.id }?.name == "ZZ renamed"))
        LibraryStore.remove(meetingId: mid, from: f.id)
        r.append(("membership removed", !LibraryStore.meetingIds(in: f.id).contains(mid)))
        // Trash, restore, purge
        LibraryStore.trash(id: mid)
        r.append(("trashed call hidden from list", !Database.shared.meetings().contains { $0.id == mid }))
        r.append(("trashed call listed in trash", Database.shared.trashedMeetings().contains { $0.0.id == mid }))
        LibraryStore.restore(id: mid)
        r.append(("restore brings it back", Database.shared.meetings().contains { $0.id == mid }))
        LibraryStore.trash(id: mid)
        r.append(("recent trash is kept", LibraryStore.purgeExpiredTrash(days: 30) == 0 && Database.shared.trashedMeetings().contains { $0.0.id == mid }))
        _ = LibraryStore.purgeExpiredTrash(days: 30, now: Date().addingTimeInterval(31 * 86400))
        r.append(("expired trash purged", !Database.shared.trashedMeetings().contains { $0.0.id == mid }))
        // Retention only deletes old calls
        let oldId = Database.shared.createImportedMeeting(title: "ZZ old call", appName: "Zoom", startedAt: Date().addingTimeInterval(-100 * 86400), endedAt: Date().addingTimeInterval(-100 * 86400))
        let newId = Database.shared.createImportedMeeting(title: "ZZ new call", appName: "Zoom", startedAt: Date(), endedAt: Date())
        Database.shared.addSegment(meetingId: oldId, t: 1, channel: "You", text: "old words")
        Database.shared.addSegment(meetingId: newId, t: 1, channel: "You", text: "new words")
        LibraryStore.retentionDays = 90
        _ = LibraryStore.applyRetention()
        r.append(("retention removes old transcript", Database.shared.segments(meetingId: oldId).isEmpty))
        r.append(("retention keeps recent transcript", Database.shared.segments(meetingId: newId).count == 1))
        LibraryStore.retentionDays = 0
        // Redaction
        let red = Redactor.redact("Mail me at jo.smith@example.com or call 801-555-1234, SSN 123-45-6789, card 4111 1111 1111 1111.")
        r.append(("redaction masks email, phone, SSN, card", !red.contains("@") && !red.contains("555-1234") && !red.contains("123-45") && !red.contains("4111") && red.contains("[email]")))
        r.append(("redaction leaves normal text", Redactor.redact("We meet on 12 March at 3 PM") == "We meet on 12 March at 3 PM"))
        // Search with folder and date filters
        let ms = Database.shared.meetings().filter { $0.id == newId || $0.id == oldId }
        LibraryStore.add(meetingId: newId, to: f.id)
        let hits = LibraryStore.search("new words", in: ms, folderId: f.id, lastDays: 7,
                                       transcriptFor: { Database.shared.transcript(meetingId: $0) }, notesFor: { _ in "" })
        r.append(("search finds transcript text in folder and date range", hits.count == 1 && hits[0].id == newId))
        let none = LibraryStore.search("new words", in: ms, folderId: nil, lastDays: nil, transcriptFor: { Database.shared.transcript(meetingId: $0) }, notesFor: { _ in "" }).filter { $0.id == oldId }
        r.append(("search does not match other call", none.isEmpty))
        // Segment delete
        if let s = Database.shared.segments(meetingId: newId).first { Database.shared.deleteSegment(id: s.id) }
        r.append(("segment delete", Database.shared.segments(meetingId: newId).isEmpty))
        // cleanup
        LibraryStore.deleteFolder(id: f.id)
        Database.shared.deleteMeeting(id: oldId); Database.shared.deleteMeeting(id: newId)
        r.append(("folder deleted", !LibraryStore.folders().contains { $0.id == f.id }))
        return r
    }
}
