import SwiftUI

// Area "Notes": private notes, templates, regenerate, edit summary, source links.

struct NotesSidebarLink: View {
    var body: some View {
        Button { FeatureNav.shared.route = .notes } label: {
            Label("Templates", systemImage: "doc.text")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
    }
}

/// Template manager: browse built-ins, favorite, create and edit your own.
struct NotesRouteView: View {
    @State private var templates: [NoteTemplate] = []
    @State private var editing: NoteTemplate?
    @State private var newName = ""
    @State private var newText = ""
    @State private var defaultId = NotesStore.defaultTemplateId

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            List {
                Section("Default for new calls") {
                    Picker("Template", selection: $defaultId) {
                        ForEach(templates) { Text($0.name).tag($0.id) }
                    }
                    .onChange(of: defaultId) { _, v in NotesStore.defaultTemplateId = v }
                }
                Section("Templates") {
                    ForEach(templates) { tpl in
                        HStack {
                            Button {
                                NotesStore.setFavorite(id: tpl.id, !tpl.favorite); reload()
                            } label: { Image(systemName: tpl.favorite ? "star.fill" : "star").foregroundStyle(.yellow) }
                                .buttonStyle(.plain)
                            Text(tpl.name)
                            if tpl.builtin { Text("built in").font(.caption2).foregroundStyle(.secondary) }
                            Spacer()
                            Button("View") { editing = tpl; newName = tpl.name; newText = tpl.instructions }
                                .controlSize(.small)
                        }
                    }
                }
            }
            .frame(width: 300)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text(editing == nil ? "New template" : (editing!.builtin ? "Built-in template (copy it to edit)" : "Edit template")).font(.headline)
                TextField("Name", text: $newName).textFieldStyle(.roundedBorder)
                TextEditor(text: $newText)
                    .font(.system(.callout, design: .monospaced))
                    .frame(minHeight: 220)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                Text("Describe the sections you want, for example: DECISIONS, ACTION ITEMS, RISKS. The call's transcript is added automatically.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(editing != nil && !(editing!.builtin) ? "Save changes" : "Save as new template") {
                        let id = (editing != nil && !(editing!.builtin)) ? editing!.id : nil
                        _ = NotesStore.saveCustom(name: newName.trimmingCharacters(in: .whitespaces), instructions: newText, id: id)
                        editing = nil; newName = ""; newText = ""; reload()
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || newText.trimmingCharacters(in: .whitespaces).isEmpty)
                    if let e = editing, !e.builtin {
                        Button("Delete", role: .destructive) { NotesStore.deleteCustom(id: e.id); editing = nil; newName = ""; newText = ""; reload() }
                    }
                    Button("Clear") { editing = nil; newName = ""; newText = "" }
                }
                Spacer()
            }
            .padding(16)
        }
        .onAppear { reload() }
    }

    private func reload() { templates = NotesStore.allTemplates(); defaultId = NotesStore.defaultTemplateId }
}

/// Under an open call's header: your private notes, template + regenerate, edit summary, sources.
struct NotesDetailSection: View {
    let meeting: Meeting
    @EnvironmentObject private var state: AppState
    @State private var open = false
    @State private var notes = ""
    @State private var loaded = false
    @State private var templates: [NoteTemplate] = []
    @State private var chosen = "general"
    @State private var editingSummary = false
    @State private var draftSummary = ""
    @State private var segments: [Segment] = []
    @State private var showSources = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Your notes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                TextEditor(text: $notes)
                    .font(.callout)
                    .frame(minHeight: 90, maxHeight: 180)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                    .onChange(of: notes) { _, v in if loaded { NotesStore.setNotes(meetingId: meeting.id, v) } }
                HStack(spacing: 8) {
                    Button("Add checkbox") { notes += (notes.isEmpty || notes.hasSuffix("\n") ? "" : "\n") + "- [ ] " }
                        .controlSize(.small)
                    Text("Points you type here steer the summary.").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                HStack(spacing: 8) {
                    Picker("Template", selection: $chosen) {
                        ForEach(templates) { Text($0.name).tag($0.id) }
                    }
                    .frame(maxWidth: 260)
                    Button("Regenerate summary") {
                        NotesStore.setChosenTemplate(meetingId: meeting.id, id: chosen)
                        state.summarize(meetingId: meeting.id)
                    }
                    .disabled(meeting.status == "recording" || state.workingOnMeeting.contains(meeting.id))
                    .controlSize(.small)
                }
                HStack(spacing: 8) {
                    Button(editingSummary ? "Save summary" : "Edit summary") {
                        if editingSummary {
                            Database.shared.setSummary(meetingId: meeting.id, summary: draftSummary)
                            state.reloadMeetings()
                        } else { draftSummary = meeting.summary }
                        editingSummary.toggle()
                    }
                    .controlSize(.small)
                    .disabled(meeting.summary.isEmpty && !editingSummary)
                    if editingSummary { Button("Cancel") { editingSummary = false }.controlSize(.small) }
                    Button(showSources ? "Hide sources" : "Show sources") { showSources.toggle() }
                        .controlSize(.small).disabled(meeting.summary.isEmpty)
                }
                if editingSummary {
                    TextEditor(text: $draftSummary)
                        .font(.callout)
                        .frame(minHeight: 140, maxHeight: 260)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                }
                if showSources {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(TraceLinks.traceableLines(summary: meeting.summary).enumerated()), id: \.offset) { _, line in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line).font(.caption.weight(.medium))
                                let src = TraceLinks.sources(for: line, segments: segments)
                                if src.isEmpty {
                                    Text("No matching transcript line found.").font(.caption2).foregroundStyle(.secondary)
                                }
                                ForEach(src) { seg in
                                    Text("\(Database.formatClock(seg.t))  \(seg.channel): \(seg.text)")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.top, 6)
        } label: {
            Label("Notes and templates", systemImage: "square.and.pencil").font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .onAppear {
            notes = NotesStore.notes(meetingId: meeting.id)
            loaded = true
            templates = NotesStore.allTemplates()
            chosen = NotesStore.chosenTemplateId(meetingId: meeting.id) ?? NotesStore.defaultTemplateId
            segments = Database.shared.segments(meetingId: meeting.id)
            if !notes.isEmpty { open = true }
        }
        .onChange(of: meeting.summary) { _, _ in segments = Database.shared.segments(meetingId: meeting.id) }
    }
}

enum NotesFeature {
    @MainActor static func start() {
        Summarizer.guidanceHook = { id in NotesStore.guidance(meetingId: id) }
    }
    @MainActor static func meetingFinished(id: Int64) {}
}

enum NotesTests {
    @MainActor static func run() -> [(String, Bool)] {
        var r: [(String, Bool)] = []
        r.append(("at least 8 built-in templates, each with instructions", NoteTemplates.builtins.count >= 17 && NoteTemplates.builtins.allSatisfy { !$0.instructions.isEmpty && !$0.name.isEmpty }))
        // Custom template round trip (kv store lives in the app database)
        let tpl = NotesStore.saveCustom(name: "ZZ test template", instructions: "SECTION A\nSECTION B")
        let found = NotesStore.template(id: tpl.id)
        r.append(("custom template saved and found", found?.name == "ZZ test template" && found?.builtin == false))
        NotesStore.setFavorite(id: tpl.id, true)
        r.append(("favorite sorts first", NotesStore.allTemplates().first?.id == tpl.id))
        NotesStore.setFavorite(id: tpl.id, false)
        NotesStore.deleteCustom(id: tpl.id)
        r.append(("custom template deleted", NotesStore.template(id: tpl.id) == nil))
        // Private notes reach the summarizer guidance
        let g = NotesStore.guidanceText(notes: "- [ ] ask about pricing")
        r.append(("typed notes appear in summarizer guidance", g.contains("ask about pricing") && g.contains("USER NOTES")))
        r.append(("empty notes add no guidance", NotesStore.guidanceText(notes: "  \n").isEmpty))
        // Markdown checkboxes
        let md = "- [ ] one\nplain"
        r.append(("checkbox toggles on", NotesMarkdown.toggleCheckbox(in: md, line: 0) == "- [x] one\nplain"))
        r.append(("checkbox toggles off", NotesMarkdown.toggleCheckbox(in: "- [x] one", line: 0) == "- [ ] one"))
        r.append(("plain line becomes checkbox", NotesMarkdown.makeCheckbox(in: md, line: 1) == "- [ ] one\n- [ ] plain"))
        // Traceability
        let segs = [
            Segment(id: 1, meetingId: 1, t: 5, channel: "You", text: "Let's start with the weather today"),
            Segment(id: 2, meetingId: 1, t: 60, channel: "Others", text: "We agreed to move the launch to March because the pricing page is not ready"),
        ]
        let src = TraceLinks.sources(for: "- Launch moved to March because pricing page not ready", segments: segs)
        r.append(("source link finds the right transcript line", src.first?.id == 2))
        r.append(("unrelated line has no source", TraceLinks.sources(for: "- Budget approved for hiring", segments: segs).isEmpty))
        r.append(("only bullets are traceable", TraceLinks.traceableLines(summary: "SUMMARY\n- Launch moved to March\nDECISIONS").count == 1))
        return r
    }
}
