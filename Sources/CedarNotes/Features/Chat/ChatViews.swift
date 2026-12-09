import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Area "Chat" views: sidebar entry (Cmd+J), full chat screen, per-meeting section.

struct ChatSidebarLink: View {
    var body: some View {
        Button { FeatureNav.shared.route = .chat } label: {
            Label("Chat", systemImage: "bubble.left.and.bubble.right")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .keyboardShortcut("j", modifiers: .command)
        .help("Chat across your meetings (Cmd+J)")
    }
}

/// Full-pane chat: pick a scope (everything, a folder, or chosen calls), then ask.
struct ChatRouteView: View {
    @State private var choice = "all"
    @State private var folders: [LibraryFolder] = []
    @State private var meetings: [Meeting] = []
    @State private var picked: Set<Int64> = []
    @State private var recipes: [ChatRecipe] = []
    @State private var editId: String?
    @State private var newName = ""
    @State private var newPrompt = ""
    @State private var importedNote = ""

    private var scope: ChatScope {
        if choice == "all" { return .all }
        if choice == "pick" { return picked.isEmpty ? .all : .meetings(picked) }
        if choice.hasPrefix("folder.") {
            return .meetings(LibraryStore.meetingIds(in: String(choice.dropFirst("folder.".count))))
        }
        return .all
    }
    private var historyKey: String? { choice == "pick" ? nil : "route." + choice }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker("Scope", selection: $choice) {
                    Text("All meetings").tag("all")
                    ForEach(folders) { f in Text("Folder: \(f.name)").tag("folder." + f.id) }
                    Text("Choose meetings…").tag("pick")
                }
                .frame(maxWidth: 320)
                Text("Answers cite the meeting and time. Everything runs on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if choice == "pick" {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(meetings) { m in
                            Button {
                                if picked.contains(m.id) { picked.remove(m.id) } else { picked.insert(m.id) }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: picked.contains(m.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(CedarTheme.accent)
                                    Text(m.title).lineLimit(1)
                                    Text(m.startedAt.formatted(date: .abbreviated, time: .omitted))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 160)
            }
            Divider()
            ChatConversationView(scope: scope, historyKey: historyKey, rewriteMeetingId: nil)
                .id(choice)
            DisclosureGroup("Manage recipes") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(recipes) { r in
                        HStack(spacing: 8) {
                            Text(r.name).font(.callout)
                            if r.builtin { Text("built in").font(.caption2).foregroundStyle(.secondary) }
                            Spacer()
                            Button(r.builtin ? "Copy to edit" : "Edit") {
                                editId = r.builtin ? nil : r.id
                                newName = r.builtin ? r.name + " copy" : r.name
                                newPrompt = r.prompt
                            }
                            .controlSize(.small)
                            if !r.builtin {
                                Button("Delete", role: .destructive) {
                                    RecipeStore.deleteCustom(id: r.id)
                                    if editId == r.id { editId = nil }
                                    reloadRecipes()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    Divider()
                    Text(editId == nil ? "New recipe" : "Edit recipe").font(.callout.weight(.semibold))
                    TextField("Name", text: $newName).textFieldStyle(.roundedBorder)
                    TextEditor(text: $newPrompt)
                        .font(.system(.callout, design: .monospaced))
                        .frame(minHeight: 70)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                    HStack {
                        Button(editId == nil ? "Add recipe" : "Save changes") {
                            _ = RecipeStore.saveCustom(name: newName.trimmingCharacters(in: .whitespaces), prompt: newPrompt, id: editId)
                            editId = nil; newName = ""; newPrompt = ""; reloadRecipes()
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || newPrompt.trimmingCharacters(in: .whitespaces).isEmpty)
                        Button("Clear") { editId = nil; newName = ""; newPrompt = "" }
                    }
                    HStack {
                        Button("Export my recipes…") {
                            guard let data = RecipeStore.exportJSON(recipes) else { return }
                            let panel = NSSavePanel()
                            panel.nameFieldStringValue = "cedarnotes-recipes.json"
                            if panel.runModal() == .OK, let url = panel.url { try? data.write(to: url) }
                        }
                        Button("Import recipes…") {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = [.json]
                            if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
                                importedNote = "Added \(RecipeStore.importJSON(data)) recipe(s)."
                                reloadRecipes()
                            }
                        }
                        if !importedNote.isEmpty { Text(importedNote).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .padding(.top, 6)
            }
            Spacer()
        }
        .padding(16)
        .onAppear {
            folders = LibraryStore.folders()
            meetings = Database.shared.meetings()
            reloadRecipes()
        }
    }

    private func reloadRecipes() { recipes = RecipeStore.all() }
}

/// Under an open call's header: chat scoped to that call, plus summary rewrite with Undo.
struct ChatDetailSection: View {
    let meeting: Meeting
    @State private var open = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            ChatConversationView(scope: .meeting(meeting.id),
                                 historyKey: "m.\(meeting.id)",
                                 rewriteMeetingId: meeting.status == "recording" ? nil : meeting.id)
                .padding(.top, 6)
        } label: {
            Label("Chat about this call", systemImage: "bubble.left.and.bubble.right").font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
    }
}

/// One chat conversation: messages, `/` recipe menu, input, optional summary rewrite.
struct ChatConversationView: View {
    let scope: ChatScope
    let historyKey: String?       // nil = conversation is not saved
    let rewriteMeetingId: Int64?  // when set, show the rewrite/undo row

    @EnvironmentObject private var state: AppState
    @State private var messages: [ChatMessage] = []
    @State private var input = ""
    @State private var pending = false
    @State private var rewriteInstruction = ""

    private var suggestions: [ChatRecipe] {
        guard input.hasPrefix("/") else { return [] }
        return RecipeStore.slashFilter(String(input.dropFirst()))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !messages.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(messages) { msg in
                            if msg.role == "user" {
                                Text(msg.text)
                                    .font(.callout.weight(.semibold))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(msg.text)
                                        .font(.callout)
                                        .textSelection(.enabled)
                                    ForEach(msg.citations) { c in
                                        Text("from \(c.title)\(c.date.map { ", " + ChatEngine.dateLabel($0) } ?? "")\(c.t.map { ", " + Database.formatClock($0) } ?? "")\(c.quote.isEmpty ? "" : ": \"" + c.quote + "\"")")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if msg.engine != nil { ChatActionRow(text: msg.text) }
                                    if let engine = msg.engine {
                                        Text("answered on-device by \(engine)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        if pending {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Thinking on-device…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(suggestions) { r in
                        Button { run(display: "/" + r.name, question: r.prompt) } label: {
                            Label(r.name, systemImage: "text.badge.star").font(.callout)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble").foregroundStyle(.secondary)
                TextField("Ask about your meetings… (type / for recipes)", text: $input)
                    .textFieldStyle(.plain)
                    .onSubmit { send() }
                if pending { ProgressView().controlSize(.small) }
                Button("Ask") { send() }
                    .controlSize(.small)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pending)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            if let mid = rewriteMeetingId {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.pencil").foregroundStyle(.secondary)
                    TextField("Rewrite the summary: how?", text: $rewriteInstruction)
                        .textFieldStyle(.plain)
                        .onSubmit { rewrite(mid) }
                    Button("Rewrite") { rewrite(mid) }
                        .controlSize(.small)
                        .disabled(rewriteInstruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pending)
                    Button("Undo") {
                        if ChatEngine.undoSummaryRewrite(meetingId: mid) { state.reloadMeetings() }
                    }
                    .controlSize(.small)
                    .disabled(!ChatEngine.canUndo(meetingId: mid))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
        .onAppear { loadHistory() }
    }

    private func loadHistory() {
        guard let key = historyKey else { messages = []; return }
        messages = ChatStore.history(key)
    }

    private func appendMessage(_ msg: ChatMessage) {
        messages.append(msg)
        if let key = historyKey { ChatStore.append(key, msg) }
    }

    private func send() {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !pending else { return }
        var display = raw
        var question = raw
        if raw.hasPrefix("/") {
            let body = String(raw.dropFirst())
            if let match = RecipeStore.all().first(where: { $0.name.lowercased() == body.lowercased() }) {
                display = "/" + match.name
                question = match.prompt
            }
        }
        run(display: display, question: question)
    }

    private func run(display: String, question: String) {
        input = ""
        appendMessage(ChatMessage(id: UUID().uuidString, role: "user", text: display, engine: nil, citations: []))
        pending = true
        let scope = self.scope
        Task { @MainActor in
            let ans = await ChatEngine.answer(question: question, scope: scope)
            appendMessage(ChatMessage(id: UUID().uuidString, role: "assistant", text: ans.text, engine: ans.engine, citations: ans.citations))
            pending = false
        }
    }

    private func rewrite(_ meetingId: Int64) {
        let instr = rewriteInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instr.isEmpty, !pending else { return }
        rewriteInstruction = ""
        pending = true
        Task { @MainActor in
            let ok = await ChatEngine.rewriteWithModel(meetingId: meetingId, instruction: instr)
            if ok {
                state.reloadMeetings()
                appendMessage(ChatMessage(id: UUID().uuidString, role: "assistant", text: "Summary rewritten. Undo restores the previous version.", engine: nil, citations: []))
            } else {
                appendMessage(ChatMessage(id: UUID().uuidString, role: "assistant", text: "Rewrite failed: no local model answered, or there is no summary yet.", engine: nil, citations: []))
            }
            pending = false
        }
    }
}
