import SwiftUI

/// Apps CedarNotes should never prompt for or auto-start on (one name per line).
enum AppMute {
    static let key = "cedarnotes.mutedApps"
    static var text: String {
        get { UserDefaults.standard.string(forKey: key) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static func isMuted(_ app: String, list: String) -> Bool {
        let a = app.lowercased().trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return false }
        return list.split(separator: "\n").map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
            .contains { !$0.isEmpty && a.contains($0) }
    }
    static func isMuted(_ app: String) -> Bool { isMuted(app, list: text) }

    static func tests() -> [(String, Bool)] {
        [
            ("AppMute: listed app is muted, matched by name", isMuted("Slack", list: "slack\nDiscord") && isMuted("Discord", list: "slack\nDiscord")),
            ("AppMute: other apps and empty list are not muted", !isMuted("zoom.us", list: "slack") && !isMuted("Slack", list: "") && !isMuted("", list: "slack")),
            ("AppMute: blank lines never match everything", !isMuted("Zoom", list: "\n\n  \n")),
        ]
    }
}

struct AppMuteSection: View {
    @State private var text = AppMute.text
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Never prompt for these apps").font(.headline)
            Text("One app name per line, for example Slack. Calls in these apps are ignored by auto-detect.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $text).font(.system(.body, design: .monospaced)).frame(height: 70)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.3)))
                .onChange(of: text) { _, v in AppMute.text = v }
        }
    }
}
