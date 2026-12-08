import Foundation
import CryptoKit
import EventKit
import Security
import CSQLCipher

// Settings, secrets and outbound calls. Everything here is user-configured:
// nothing is sent anywhere until the user pastes a URL or token.

enum ShareSecrets {
    static let service = "com.cedarbench.cedarnotes.share"
    static func get(_ account: String) -> String { KeychainStore.load(account: account, service: service) ?? "" }
    static func set(_ value: String, _ account: String) {
        if value.isEmpty { KeychainStore.delete(account: account, service: service) }
        else { KeychainStore.save(value, account: account, service: service, thisDeviceOnly: true) }
    }
    static let slack = "slackWebhook"
    static let webhook = "genericWebhook"
    static let webhookAuth = "genericWebhookAuth"
    static let webhookSecret = "genericWebhookSecret"
    static let notion = "notionToken"
    static let apiToken = "localApiToken"

    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// The local API token, created on first use.
    static func apiTokenValue() -> String {
        let existing = get(apiToken)
        if !existing.isEmpty { return existing }
        let t = randomToken()
        set(t, apiToken)
        return t
    }
}

enum ShareSettings {
    private static let d = UserDefaults.standard
    static func bool(_ key: String, default def: Bool = false) -> Bool {
        d.object(forKey: key) == nil ? def : d.bool(forKey: key)
    }
    static func set(_ v: Bool, _ key: String) { d.set(v, forKey: key) }
    static func string(_ key: String, default def: String = "") -> String { d.string(forKey: key) ?? def }
    static func set(_ v: String, _ key: String) { d.set(v, forKey: key) }
    static func set(_ v: Int, _ key: String) { d.set(v, forKey: key) }

    static let autoSlack = "share.autoSlack"
    static let autoWebhook = "share.autoWebhook"
    static let autoNotion = "share.autoNotion"
    static let webhookTranscript = "share.webhookTranscript"
    static let notionTranscript = "share.notionTranscript"
    static let notionParent = "share.notionParent"
    static let notionIsDatabase = "share.notionIsDatabase"
    static let notionTitleProp = "share.notionTitleProp"
    static let serverEnabled = "share.serverEnabled"
    static let serverPort = "share.serverPort"
    static let serverWrite = "share.serverWrite"

    static var port: UInt16 {
        let p = d.integer(forKey: serverPort)
        return (1024...65535).contains(p) ? UInt16(p) : 8765
    }
}

enum WebhookSigning {
    /// Lowercase hex HMAC-SHA256 of "<timestamp>.<body>".
    static func signature(secret: String, timestamp: String, body: Data) -> String {
        var msg = Data(timestamp.utf8); msg.append(UInt8(ascii: ".")); msg.append(body)
        let mac = HMAC<SHA256>.authenticationCode(for: msg, using: SymmetricKey(data: Data(secret.utf8)))
        return mac.map { String(format: "%02x", $0) }.joined()
    }
}

enum ShareSender {
    struct Outcome { var ok: Bool; var message: String }

    static func post(_ url: URL, body: Data, headers: [String: String]) async -> Outcome {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(code) { return Outcome(ok: true, message: "Sent.") }
            let text = String(data: data, encoding: .utf8) ?? ""
            return Outcome(ok: false, message: "Server answered \(code). \(text.prefix(160))")
        } catch {
            return Outcome(ok: false, message: "Could not reach the server: \(error.localizedDescription)")
        }
    }

    static func slack(_ m: ShareMeeting) async -> Outcome {
        let s = ShareSecrets.get(ShareSecrets.slack)
        guard ShareDataPayloadCheck.ok(s), let url = URL(string: s), let body = SharePayloads.json(SharePayloads.slack(m)) else {
            return Outcome(ok: false, message: "Add a Slack webhook URL (https) in Share settings first.")
        }
        return await post(url, body: body, headers: [:])
    }

    static func webhook(_ m: ShareMeeting) async -> Outcome {
        let s = ShareSecrets.get(ShareSecrets.webhook)
        guard ShareDataPayloadCheck.ok(s), let url = URL(string: s),
              let body = SharePayloads.json(SharePayloads.webhook(m, includeTranscript: ShareSettings.bool(ShareSettings.webhookTranscript))) else {
            return Outcome(ok: false, message: "Add a webhook URL (https) in Share settings first.")
        }
        var headers: [String: String] = [:]
        let auth = ShareSecrets.get(ShareSecrets.webhookAuth)
        if !auth.isEmpty { headers["Authorization"] = auth }
        let secret = ShareSecrets.get(ShareSecrets.webhookSecret)
        if !secret.isEmpty {
            let ts = String(Int(Date().timeIntervalSince1970))
            headers["X-CedarNotes-Timestamp"] = ts
            headers["X-CedarNotes-Signature"] = "sha256=" + WebhookSigning.signature(secret: secret, timestamp: ts, body: body)
        }
        // Retry up to three times on network errors and 5xx answers.
        var last = Outcome(ok: false, message: "")
        for attempt in 0..<3 {
            last = await post(url, body: body, headers: headers)
            if last.ok || last.message.hasPrefix("Server answered 4") { break }
            if attempt < 2 { try? await Task.sleep(nanoseconds: UInt64(2_000_000_000 << attempt)) }
        }
        return last
    }

    static func notion(_ m: ShareMeeting) async -> Outcome {
        let token = ShareSecrets.get(ShareSecrets.notion)
        let parent = ShareSettings.string(ShareSettings.notionParent).trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty || parent.isEmpty { return Outcome(ok: false, message: "Add a Notion token and a parent page or database ID in Share settings first.") }
        let prop = ShareSettings.string(ShareSettings.notionTitleProp, default: "Name")
        let payload = SharePayloads.notionPage(m, parentId: parent, parentIsDatabase: ShareSettings.bool(ShareSettings.notionIsDatabase),
                                               titleProperty: prop.isEmpty ? "Name" : prop,
                                               includeTranscript: ShareSettings.bool(ShareSettings.notionTranscript))
        guard let body = SharePayloads.json(payload), let url = URL(string: "https://api.notion.com/v1/pages") else {
            return Outcome(ok: false, message: "Could not build the Notion page.")
        }
        return await post(url, body: body, headers: ["Authorization": "Bearer " + token, "Notion-Version": "2022-06-28"])
    }
}

enum ShareDataPayloadCheck {
    static func ok(_ s: String) -> Bool { !s.isEmpty && SharePayloads.isAllowedWebhookURL(s) }
}

enum ShareReminders {
    static func add(items: [String], callTitle: String, done: @escaping (String) -> Void) {
        let store = EKEventStore()
        store.requestFullAccessToReminders { granted, _ in
            DispatchQueue.main.async {
                guard granted else {
                    done("Reminders access was not granted. Allow it in System Settings > Privacy & Security > Reminders.")
                    return
                }
                guard let list = store.defaultCalendarForNewReminders() else {
                    done("No default Reminders list found.")
                    return
                }
                var added = 0
                for item in items {
                    let r = EKReminder(eventStore: store)
                    r.title = item
                    r.notes = "From call: " + callTitle
                    r.calendar = list
                    if (try? store.save(r, commit: false)) != nil { added += 1 }
                }
                do { try store.commit() } catch { done("Could not save reminders: \(error.localizedDescription)"); return }
                done("Added \(added) reminder\(added == 1 ? "" : "s") to \(list.title).")
            }
        }
    }
}

/// Real data behind the exports and the local server.
enum ShareStore {
    static func load(_ m: Meeting) -> ShareMeeting {
        let ents = Database.shared.entities(meetingId: m.id)
        let segs = Database.shared.segments(meetingId: m.id).map { ExportSegment(t: $0.t, channel: $0.channel, text: $0.text) }
        return ShareMeeting(id: m.id, title: m.title, appName: m.appName, startedAt: m.startedAt, endedAt: m.endedAt,
                            summary: m.summary, segments: segs, people: ents.people, orgs: ents.organizations)
    }

    static func all() -> [ShareMeeting] {
        Database.shared.meetings().filter { $0.status == "done" }.map(load)
    }

    static func one(id: Int64) -> ShareMeeting? {
        Database.shared.meetings().first { $0.id == id }.map(load)
    }

    static func createTables() {
        Database.shared.exec("CREATE TABLE IF NOT EXISTS share_sent (meeting_id INTEGER NOT NULL, target TEXT NOT NULL, PRIMARY KEY (meeting_id, target));")
    }

    static func wasSent(_ id: Int64, _ target: String) -> Bool {
        guard let stmt = Database.shared.prepare("SELECT 1 FROM share_sent WHERE meeting_id = ? AND target = ?;") else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        Database.shared.bindText(stmt, 2, target)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    static func markSent(_ id: Int64, _ target: String) {
        guard let stmt = Database.shared.prepare("INSERT OR IGNORE INTO share_sent (meeting_id, target) VALUES (?, ?);") else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        Database.shared.bindText(stmt, 2, target)
        _ = sqlite3_step(stmt)
    }
}

final class RealShareData: ShareDataSource {
    private func onMain<T>(_ work: () -> T) -> T {
        if Thread.isMainThread { return work() }
        return DispatchQueue.main.sync(execute: work)
    }
    func allMeetings() -> [ShareMeeting] { onMain { ShareStore.all() } }
    func setSummary(id: Int64, summary: String) -> Bool {
        onMain { () -> Bool in Database.shared.setSummary(meetingId: id, summary: summary); return true }
    }
    func setTitle(id: Int64, title: String) -> Bool {
        onMain { () -> Bool in Database.shared.setTitle(meetingId: id, title: title); return true }
    }
    func templates() -> [[String: String]] {
        onMain { NotesStore.allTemplates().map { ["id": $0.id, "name": $0.name, "builtin": $0.builtin ? "true" : "false"] } }
    }
    func folders() -> [[String: String]] {
        onMain { LibraryStore.folders().map { ["id": $0.id, "name": $0.name] } }
    }
    func createFolder(name: String) -> String? {
        onMain { LibraryStore.createFolder(name: name.trimmingCharacters(in: .whitespacesAndNewlines)).id }
    }
    func trashMeeting(id: Int64) -> Bool {
        onMain { () -> Bool in LibraryStore.trash(id: id); return true }
    }
    func importTranscript(text: String, title: String) -> String? {
        onMain { () -> String? in
            guard let r = try? TranscriptImport.importText(text, title: title, date: Date()) else { return nil }
            MainActor.assumeIsolated { AppState.shared.reloadMeetings() }
            return "Imported \(r.segments) lines as call \(r.meetingId): \(r.title)"
        }
    }
    func agentBrief() -> String {
        onMain { AgentBrief.build(meetings: ShareStore.all(), profile: PeopleStore.profile()) }
    }
}

/// Owns the local server's lifecycle.
@MainActor
final class ShareServerController: ObservableObject {
    static let shared = ShareServerController()
    @Published private(set) var running = false
    @Published private(set) var status = "Off"
    private let server = ShareHTTPServer()
    private let data = RealShareData()

    func applySettings() {
        if ShareSettings.bool(ShareSettings.serverEnabled) { start() } else { stop() }
    }

    func start() {
        let token = ShareSecrets.apiTokenValue()
        let readOnly = !ShareSettings.bool(ShareSettings.serverWrite)
        let source = data
        let ok = server.start(port: ShareSettings.port) { req in
            ShareAPI.handle(req, source: source, config: ShareServerConfig(token: token, readOnly: readOnly))
        }
        running = ok
        status = ok ? "Running on 127.0.0.1:\(server.port)" + (readOnly ? " (read-only)" : " (read and write)") : "Could not start: port \(ShareSettings.port) is busy"
    }

    func stop() {
        server.stop()
        running = false
        status = "Off"
    }

    func regenerateToken() {
        ShareSecrets.set(ShareSecrets.randomToken(), ShareSecrets.apiToken)
        if running { start() }
    }
}
