import SwiftUI
import AppKit

// Chat answers can act: open an email draft, post to Slack. Always asks first.

enum ChatActions {
    /// A mailto: link that opens a new Mail draft with the answer as the body.
    static func mailtoURL(subject: String, body: String) -> URL? {
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = ""
        c.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: String(body.prefix(6000)))]
        guard var s = c.string else { return nil }
        // URLComponents leaves '+' and '&' inside values alone; make sure spaces are %20.
        s = s.replacingOccurrences(of: "+", with: "%2B")
        return URL(string: s)
    }

    static func slackBody(_ text: String) -> Data? {
        SharePayloads.json(["text": SharePayloads.slackEscape(String(text.prefix(3000)))])
    }

    @MainActor static func confirm(_ title: String, _ detail: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.addButton(withTitle: "Do it")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    @MainActor static func draftEmail(_ text: String) {
        guard confirm("Open an email draft?", "Mail opens a new draft with this answer. Nothing is sent until you press Send.") else { return }
        if let u = mailtoURL(subject: "Notes from CedarNotes", body: text) { NSWorkspace.shared.open(u) }
    }

    @MainActor static func postToSlack(_ text: String) {
        let hook = ShareSecrets.get(ShareSecrets.slack)
        guard ShareDataPayloadCheck.ok(hook), let url = URL(string: hook), let body = slackBody(text) else { _ = confirm("Slack isn't set up", "Add a Slack webhook in Share first."); return }
        guard confirm("Post this to Slack?", String(text.prefix(300))) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        URLSession.shared.dataTask(with: req).resume()
    }

    @MainActor static func tests() -> [(String, Bool)] {
        let u = ChatActions.mailtoURL(subject: "Hi there", body: "Line one & two\nTotal: 5+5")
        let s = u?.absoluteString ?? ""
        let j = slackBody("hello <world>").flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return [
            ("ChatActions: mailto link has scheme, subject and encoded body", s.hasPrefix("mailto:?") && s.contains("subject=Hi%20there") && s.contains("%0A") && s.contains("%2B")),
            ("ChatActions: mailto link keeps & inside the body encoded", !s.contains("one & two")),
            ("ChatActions: Slack body is JSON with escaped text", j.contains("\"text\"") && j.contains("&lt;world&gt;")),
        ]
    }
}

struct ChatActionRow: View {
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
            Button("Draft email") { ChatActions.draftEmail(text) }
            Button("Post to Slack") { ChatActions.postToSlack(text) }
            Button("Add follow-up to Calendar") { ChatCalendar.add(answer: text) }
        }
        .buttonStyle(.link)
        .font(.caption)
    }
}
