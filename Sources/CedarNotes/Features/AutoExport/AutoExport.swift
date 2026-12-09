import SwiftUI
import AppKit

// Extra (beyond Granola): every finished call is saved as a Markdown file in a
// folder you choose, so your notes live in plain files you own.

enum AutoExport {
    static let key = "cedarnotes.autoexport.path"
    static var folderPath: String {
        get { UserDefaults.standard.string(forKey: key) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Writes (or rewrites) the Markdown file for one call. Returns the file written.
    @discardableResult
    static func write(_ export: ExportMeeting, to folder: URL) -> URL? {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(NotesExporter.filename(export))
            try NotesExporter.markdown(export).write(to: file, atomically: true, encoding: .utf8)
            return file
        } catch { return nil }
    }

    static func meetingFinished(id: Int64) {
        let path = folderPath
        guard !path.isEmpty, let m = Database.shared.meetings().first(where: { $0.id == id }) else { return }
        let segs = Database.shared.segments(meetingId: id).map { ExportSegment(t: $0.t, channel: $0.channel, text: $0.text) }
        let e = ExportMeeting(title: m.title, appName: m.appName, startedAt: m.startedAt, endedAt: m.endedAt, summary: m.summary, segments: segs)
        if write(e, to: URL(fileURLWithPath: path, isDirectory: true)) == nil {
            NSLog("CedarNotes: auto-export to \(path) failed")
        }
    }

    @MainActor static func tests() -> [(String, Bool)] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cn-autoexport-\(UUID().uuidString)")
        let e = ExportMeeting(title: "Auto export test", appName: "Zoom", startedAt: Date(), endedAt: nil, summary: "Short summary", segments: [ExportSegment(t: 3, channel: "You", text: "hello")])
        let f = write(e, to: dir)
        let text = f.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let again = write(e, to: dir)
        let count = (try? FileManager.default.contentsOfDirectory(atPath: dir.path).count) ?? -1
        try? FileManager.default.removeItem(at: dir)
        return [
            ("AutoExport: creates the folder and a Markdown file with the summary", f != nil && text.contains("Short summary") && text.contains("hello")),
            ("AutoExport: writing again replaces the same file", again == f && count == 1),
        ]
    }
}

struct AutoExportSection: View {
    @State private var path = AutoExport.folderPath
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Auto-save notes as files").font(.headline)
            Text(path.isEmpty ? "Off. Pick a folder and every finished call is saved there as a Markdown file." : "Saving every finished call to \(path)")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Choose folder…") {
                    let p = NSOpenPanel()
                    p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                    if p.runModal() == .OK, let u = p.url { AutoExport.folderPath = u.path; path = u.path }
                }
                if !path.isEmpty { Button("Turn off") { AutoExport.folderPath = ""; path = "" } }
            }
        }
    }
}
