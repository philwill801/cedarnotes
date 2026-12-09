import SwiftUI

// Cmd+K command palette: jump to any section or call by typing.

enum PaletteItem: Identifiable, Hashable {
    case route(FeatureRoute)
    case meeting(Int64, String)
    case newNote
    var id: String {
        switch self { case .route(let r): return "r-" + r.rawValue; case .meeting(let i, _): return "m-\(i)"; case .newNote: return "new-note" }
    }
    var title: String {
        switch self { case .route(let r): return "Go to " + r.title; case .meeting(_, let t): return t; case .newNote: return "New note (no recording)" }
    }
}

enum PaletteLogic {
    /// Items matching the query: sections first, then calls by title or summary text.
    static func items(query: String, meetings: [Meeting], limit: Int = 12) -> [PaletteItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var out: [PaletteItem] = (q.isEmpty || "new note".contains(q) || q.hasPrefix("new")) ? [.newNote] : []
        out += FeatureRoute.allCases
            .filter { q.isEmpty || $0.title.lowercased().contains(q) }
            .map { .route($0) }
        if !q.isEmpty {
            for m in meetings where m.title.lowercased().contains(q) || m.summary.lowercased().contains(q) {
                out.append(.meeting(m.id, m.title.isEmpty ? "Untitled call" : m.title))
            }
        }
        return Array(out.prefix(limit))
    }
}

struct PaletteView: View {
    @EnvironmentObject var state: AppState
    @Binding var shown: Bool
    @State private var query = ""
    var body: some View {
        let items = PaletteLogic.items(query: query, meetings: state.meetings)
        VStack(alignment: .leading, spacing: 8) {
            TextField("Jump to a section or call…", text: $query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let f = items.first { go(f) } }
            ForEach(items) { it in
                Button { go(it) } label: {
                    Text(it.title).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
            Text("Enter opens the first result. Esc closes.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 420)
    }
    private func go(_ it: PaletteItem) {
        switch it {
        case .route(let r): FeatureNav.shared.route = r
        case .meeting(let id, _): FeatureNav.shared.route = nil; state.selectedMeetingId = id
        case .newNote:
            // An ad-hoc note: no recording, just a place to type and ask questions.
            let title = "Note, " + DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short)
            let id = Database.shared.createMeeting(appName: "Note", title: title)
            Database.shared.setEnded(id: id, at: Date())
            state.reloadMeetings()
            FeatureNav.shared.route = nil
            state.selectedMeetingId = id
        }
        shown = false
    }
}

struct PaletteHost: View {
    @State private var shown = false
    var body: some View {
        Button("") { shown = true }
            .keyboardShortcut("k", modifiers: .command)
            .frame(width: 0, height: 0).opacity(0)
            .sheet(isPresented: $shown) { PaletteView(shown: $shown) }
    }
}

enum PaletteTests {
    static func run() -> [(String, Bool)] {
        var r: [(String, Bool)] = []
        let ms = [Meeting(id: 1, startedAt: Date(), endedAt: nil, appName: "", title: "Budget review", summary: "", status: "done"),
                  Meeting(id: 2, startedAt: Date(), endedAt: nil, appName: "", title: "Standup", summary: "talked budget", status: "done")]
        r.append(("empty query lists new note and sections", PaletteLogic.items(query: "", meetings: ms).count == FeatureRoute.allCases.count + 1))
        r.append(("new note is offered for an empty query and for 'new'", PaletteLogic.items(query: "", meetings: ms).first == .newNote && PaletteLogic.items(query: "new", meetings: ms).contains(.newNote)))
        let b = PaletteLogic.items(query: "budget", meetings: ms)
        r.append(("query finds calls by title and summary", b.contains(.meeting(1, "Budget review")) && b.contains(.meeting(2, "Standup"))))
        r.append(("query finds sections", PaletteLogic.items(query: "chat", meetings: ms).contains(.route(.chat))))
        return r
    }
}
