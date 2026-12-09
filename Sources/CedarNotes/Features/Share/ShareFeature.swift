import SwiftUI
import AppKit

// Area "Share" (branch feature/share-integrations): export as Markdown, PDF and
// CSV; share sheet; Slack and generic webhooks; Notion; Apple Reminders; a
// local MCP and REST server. All user-configured, nothing leaves by default.

enum ShareUI {
    static func save(_ data: Data, name: String) -> String {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return "" }
        do { try data.write(to: url, options: .atomic); return "Saved \(url.lastPathComponent)." }
        catch { return "Could not save: \(error.localizedDescription)" }
    }

    static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export here"
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func safeName(_ m: ShareMeeting, ext: String) -> String {
        let md = NotesExporter.filename(m.exportMeeting)
        return (md as NSString).deletingPathExtension + "." + ext
    }
}

struct ShareSidebarLink: View {
    var body: some View {
        Button {
            FeatureNav.shared.route = .share
        } label: {
            Label("Share & Integrations", systemImage: "square.and.arrow.up")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }
}

struct ShareRouteView: View {
    @ObservedObject private var server = ShareServerController.shared
    @State private var message = ""
    @State private var includeTranscript = true
    @State private var slack = ShareSecrets.get(ShareSecrets.slack)
    @State private var webhook = ShareSecrets.get(ShareSecrets.webhook)
    @State private var webhookAuth = ShareSecrets.get(ShareSecrets.webhookAuth)
    @State private var webhookSecret = ShareSecrets.get(ShareSecrets.webhookSecret)
    @State private var notionToken = ShareSecrets.get(ShareSecrets.notion)
    @State private var notionParent = ShareSettings.string(ShareSettings.notionParent)
    @State private var notionIsDB = ShareSettings.bool(ShareSettings.notionIsDatabase)
    @State private var notionTitleProp = ShareSettings.string(ShareSettings.notionTitleProp, default: "Name")
    @State private var autoSlack = ShareSettings.bool(ShareSettings.autoSlack)
    @State private var autoWebhook = ShareSettings.bool(ShareSettings.autoWebhook)
    @State private var autoNotion = ShareSettings.bool(ShareSettings.autoNotion)
    @State private var webhookTranscript = ShareSettings.bool(ShareSettings.webhookTranscript)
    @State private var notionTranscript = ShareSettings.bool(ShareSettings.notionTranscript)
    @State private var serverOn = ShareSettings.bool(ShareSettings.serverEnabled)
    @State private var serverWrite = ShareSettings.bool(ShareSettings.serverWrite)
    @State private var port = String(ShareSettings.port)
    @State private var tokenShown = false
    @State private var token = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Share & Integrations").font(.title2.weight(.semibold))
                if !message.isEmpty { Text(message).font(.callout).foregroundStyle(CedarTheme.accent) }
                exportSection
                Divider()
                AutoExportSection()
                Divider()
                ShareCRMSection()
                Divider()
                slackSection
                Divider()
                webhookSection
                Divider()
                notionSection
                Divider()
                serverSection
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Export

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Export all calls").font(.headline)
            Toggle("Include transcripts", isOn: $includeTranscript)
            HStack {
                Button("Markdown folder...") {
                    guard let dir = ShareUI.chooseFolder() else { return }
                    let all = ShareStore.all()
                    var n = 0
                    for m in all {
                        let url = dir.appendingPathComponent(NotesExporter.filename(m.exportMeeting))
                        var md = NotesExporter.markdown(includeTranscript ? m.exportMeeting : ExportMeeting(title: m.title, appName: m.appName, startedAt: m.startedAt, endedAt: m.endedAt, summary: m.summary, segments: []))
                        if !m.actionItems.isEmpty { md += "\n## Action items\n\n" + m.actionItems.map { "- [ ] " + $0 }.joined(separator: "\n") + "\n" }
                        if (try? md.write(to: url, atomically: true, encoding: .utf8)) != nil { n += 1 }
                    }
                    message = "Exported \(n) call\(n == 1 ? "" : "s") as Markdown."
                }
                Button("PDF...") {
                    let all = ShareStore.all()
                    message = ShareUI.save(SharePDF.data(all, includeTranscript: includeTranscript), name: "CedarNotes export.pdf")
                }
                Button("CSV (one row per call)...") {
                    message = ShareUI.save(Data(ShareCSV.meetings(ShareStore.all()).utf8), name: "CedarNotes calls.csv")
                }
                Button("CSV (transcript lines)...") {
                    message = ShareUI.save(Data(ShareCSV.transcripts(ShareStore.all()).utf8), name: "CedarNotes transcripts.csv")
                }
            }
            Text("For a single call, open it and use the Share section under its header.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Slack / webhook / Notion

    private var slackSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Slack").font(.headline)
            SecureField("Incoming webhook URL (https://hooks.slack.com/...)", text: $slack)
                .textFieldStyle(.roundedBorder)
                .onChange(of: slack) { _, v in ShareSecrets.set(v.trimmingCharacters(in: .whitespacesAndNewlines), ShareSecrets.slack) }
            Toggle("Post automatically when a call's notes are ready", isOn: $autoSlack)
                .onChange(of: autoSlack) { _, v in ShareSettings.set(v, ShareSettings.autoSlack) }
            Text("Stored in the macOS Keychain on this Mac. Create the webhook in your own Slack workspace.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var webhookSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Webhook (Zapier, Make, n8n, your own server)").font(.headline)
            SecureField("Webhook URL (https)", text: $webhook)
                .textFieldStyle(.roundedBorder)
                .onChange(of: webhook) { _, v in ShareSecrets.set(v.trimmingCharacters(in: .whitespacesAndNewlines), ShareSecrets.webhook) }
            SecureField("Authorization header value (optional)", text: $webhookAuth)
                .textFieldStyle(.roundedBorder)
                .onChange(of: webhookAuth) { _, v in ShareSecrets.set(v, ShareSecrets.webhookAuth) }
            SecureField("Signing secret (optional, adds X-CedarNotes-Signature)", text: $webhookSecret)
                .textFieldStyle(.roundedBorder)
                .onChange(of: webhookSecret) { _, v in ShareSecrets.set(v, ShareSecrets.webhookSecret) }
            Toggle("Include the full transcript", isOn: $webhookTranscript)
                .onChange(of: webhookTranscript) { _, v in ShareSettings.set(v, ShareSettings.webhookTranscript) }
            Toggle("Send automatically when a call's notes are ready", isOn: $autoWebhook)
                .onChange(of: autoWebhook) { _, v in ShareSettings.set(v, ShareSettings.autoWebhook) }
        }
    }

    private var notionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Notion").font(.headline)
            SecureField("Internal integration token (secret_... or ntn_...)", text: $notionToken)
                .textFieldStyle(.roundedBorder)
                .onChange(of: notionToken) { _, v in ShareSecrets.set(v.trimmingCharacters(in: .whitespacesAndNewlines), ShareSecrets.notion) }
            TextField("Parent page or database ID", text: $notionParent)
                .textFieldStyle(.roundedBorder)
                .onChange(of: notionParent) { _, v in ShareSettings.set(v, ShareSettings.notionParent) }
            Toggle("The parent is a database", isOn: $notionIsDB)
                .onChange(of: notionIsDB) { _, v in ShareSettings.set(v, ShareSettings.notionIsDatabase) }
            if notionIsDB {
                TextField("Title column name", text: $notionTitleProp)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: notionTitleProp) { _, v in ShareSettings.set(v, ShareSettings.notionTitleProp) }
            }
            Toggle("Include the full transcript", isOn: $notionTranscript)
                .onChange(of: notionTranscript) { _, v in ShareSettings.set(v, ShareSettings.notionTranscript) }
            Toggle("Create a page automatically when a call's notes are ready", isOn: $autoNotion)
                .onChange(of: autoNotion) { _, v in ShareSettings.set(v, ShareSettings.autoNotion) }
            Text("Create an internal integration in your Notion settings and share the parent page or database with it.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Local server

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Local API and MCP server").font(.headline)
            Text("Lets AI tools on this Mac read your notes. It only listens on 127.0.0.1 and needs the token below.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Turn on the local server", isOn: $serverOn)
                .onChange(of: serverOn) { _, v in
                    ShareSettings.set(v, ShareSettings.serverEnabled)
                    ShareServerController.shared.applySettings()
                }
            Toggle("Allow tools to change summaries and titles (off = read-only)", isOn: $serverWrite)
                .onChange(of: serverWrite) { _, v in
                    ShareSettings.set(v, ShareSettings.serverWrite)
                    if serverOn { ShareServerController.shared.applySettings() }
                }
            HStack {
                Text("Port")
                TextField("8765", text: $port).frame(width: 80).textFieldStyle(.roundedBorder)
                    .onChange(of: port) { _, v in
                        ShareSettings.set(Int(v) ?? 8765, "share.serverPort")
                    }
                Text(server.status).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button(tokenShown ? "Hide token" : "Show token") {
                    tokenShown.toggle()
                    if tokenShown { token = ShareSecrets.apiTokenValue() }
                }
                Button("Copy token") { copy(ShareSecrets.apiTokenValue()) }
                Button("Copy MCP config") { copy(mcpConfig()) }
                Button("Make a new token") {
                    ShareServerController.shared.regenerateToken()
                    token = ShareSecrets.apiTokenValue()
                    message = "New token created. Old one no longer works."
                }
            }
            if tokenShown { Text(token).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
            Text("REST: GET http://127.0.0.1:\(port)/api/meetings, /api/meetings/ID, /api/search?q=...  MCP: POST http://127.0.0.1:\(port)/mcp with the header Authorization: Bearer TOKEN. Apps that only speak stdio MCP can use the mcp-remote bridge.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        message = "Copied."
    }

    private func mcpConfig() -> String {
        "{\n  \"mcpServers\": {\n    \"cedarnotes\": {\n      \"url\": \"http://127.0.0.1:\(ShareSettings.port)/mcp\",\n      \"headers\": { \"Authorization\": \"Bearer \(ShareSecrets.apiTokenValue())\" }\n    }\n  }\n}"
    }
}

/// Section under an open call: export, share, send.
struct ShareDetailSection: View {
    let meeting: Meeting
    @State private var message = ""
    @State private var busy = false

    private func snapshot() -> ShareMeeting { ShareStore.load(meeting) }

    var body: some View {
        if meeting.status == "done" {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.up")
                    Text("Share").font(.subheadline.weight(.semibold))
                    Spacer()
                    Menu("Export") {
                        Button("Markdown...") {
                            let m = snapshot()
                            message = ShareUI.save(Data(NotesExporter.markdown(m.exportMeeting).utf8), name: ShareUI.safeName(m, ext: "md"))
                        }
                        Button("PDF...") {
                            let m = snapshot()
                            message = ShareUI.save(SharePDF.data([m], includeTranscript: true), name: ShareUI.safeName(m, ext: "pdf"))
                        }
                        Button("CSV...") {
                            let m = snapshot()
                            message = ShareUI.save(Data(ShareCSV.transcripts([m]).utf8), name: ShareUI.safeName(m, ext: "csv"))
                        }
                    }
                    .fixedSize()
                    ShareLink(item: shareText()) { Label("Share", systemImage: "square.and.arrow.up") }
                    Menu("Send to") {
                        Button("Slack") { send { await ShareSender.slack($0) } }
                        Button("Webhook") { send { await ShareSender.webhook($0) } }
                        Button("Notion") { send { await ShareSender.notion($0) } }
                        Divider()
                        Button("Action items to Reminders") {
                            let m = snapshot()
                            let items = m.actionItems
                            if items.isEmpty { message = "No open action items found in the summary." }
                            else { ShareReminders.add(items: items, callTitle: m.title) { message = $0 } }
                        }
                    }
                    .fixedSize()
                    .disabled(busy)
                }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(12)
            .background(CedarTheme.accentSoft)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
        }
    }

    private func shareText() -> String {
        var t = meeting.title + "\n\n"
        t += meeting.summary.isEmpty ? "(No summary yet.)" : meeting.summary
        return t
    }

    private func send(_ action: @escaping (ShareMeeting) async -> ShareSender.Outcome) {
        busy = true
        message = "Sending..."
        let m = snapshot()
        Task {
            let r = await action(m)
            message = r.message
            busy = false
        }
    }
}

enum ShareFeature {
    @MainActor static func start() {
        ShareStore.createTables()
        ShareServerController.shared.applySettings()
    }

    /// Auto-post to the targets the user switched on. Waits briefly so people
    /// and company extraction has finished, and never posts a call twice.
    @MainActor static func meetingFinished(id: Int64) {
        let autoSlack = ShareSettings.bool(ShareSettings.autoSlack)
        let autoWebhook = ShareSettings.bool(ShareSettings.autoWebhook)
        let autoNotion = ShareSettings.bool(ShareSettings.autoNotion)
        if !(autoSlack || autoWebhook || autoNotion) { return }
        Task {
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let m = ShareStore.one(id: id) else { return }
            if m.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && m.segments.isEmpty { return }
            if autoSlack, !ShareStore.wasSent(id, "slack") {
                if await ShareSender.slack(m).ok { ShareStore.markSent(id, "slack") }
            }
            if autoWebhook, !ShareStore.wasSent(id, "webhook") {
                if await ShareSender.webhook(m).ok { ShareStore.markSent(id, "webhook") }
            }
            if autoNotion, !ShareStore.wasSent(id, "notion") {
                if await ShareSender.notion(m).ok { ShareStore.markSent(id, "notion") }
            }
        }
    }
}
