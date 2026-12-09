import SwiftUI

// CRM push with the user's own token: HubSpot and Pipedrive notes.
// Notes are created unattached (no contact/deal link); attach them in the CRM.
// Request shapes follow the vendors' public docs; they have NOT been run against a live account.

enum ShareCRM {
    static let hubspotKey = "crmHubspotToken"
    static let pipedriveKey = "crmPipedriveToken"

    static func noteText(_ m: ShareMeeting) -> String {
        var t = m.title + "\n" + ShareFormat.iso(m.startedAt) + "\n\n" + m.summary
        if t.count > 60000 { t = String(t.prefix(60000)) }
        return t
    }

    static func htmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    static func hubspotRequest(_ m: ShareMeeting, token: String) -> URLRequest? {
        guard !token.isEmpty, let url = URL(string: "https://api.hubapi.com/crm/v3/objects/notes") else { return nil }
        let body: [String: Any] = ["properties": [
            "hs_timestamp": ShareFormat.iso(m.startedAt),
            "hs_note_body": htmlEscape(noteText(m)).replacingOccurrences(of: "\n", with: "<br>"),
        ]]
        guard let data = SharePayloads.json(body) else { return nil }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"; r.httpBody = data
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return r
    }

    static func pipedriveRequest(_ m: ShareMeeting, token: String) -> URLRequest? {
        guard !token.isEmpty, let url = URL(string: "https://api.pipedrive.com/v1/notes") else { return nil }
        guard let data = SharePayloads.json(["content": htmlEscape(noteText(m)).replacingOccurrences(of: "\n", with: "<br>")]) else { return nil }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"; r.httpBody = data
        r.setValue(token, forHTTPHeaderField: "x-api-token")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return r
    }

    static func send(_ req: URLRequest) async -> String {
        var r = req; r.timeoutInterval = 20
        do {
            let (_, resp) = try await URLSession.shared.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return (200..<300).contains(code) ? "Sent." : "The CRM answered \(code). Check the token."
        } catch { return "Could not reach the CRM: \(error.localizedDescription)" }
    }

    static func tests() -> [(String, Bool)] {
        let m = ShareMeeting(id: 1, title: "Acme <kickoff>", appName: "Zoom", startedAt: Date(timeIntervalSince1970: 1_700_000_000), endedAt: nil, summary: "We agreed & moved on", segments: [], people: [], orgs: [])
        let h = hubspotRequest(m, token: "tok")
        let p = pipedriveRequest(m, token: "tok")
        let hb = h?.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return [
            ("CRM: HubSpot note request targets the notes endpoint with a bearer token", h?.url?.absoluteString == "https://api.hubapi.com/crm/v3/objects/notes" && h?.value(forHTTPHeaderField: "Authorization") == "Bearer tok" && h?.httpMethod == "POST"),
            ("CRM: HubSpot body is escaped and has a timestamp", hb.contains("hs_note_body") && hb.contains("&lt;kickoff&gt;") && hb.contains("hs_timestamp")),
            ("CRM: Pipedrive note request uses the token header, not the URL", p?.url?.absoluteString == "https://api.pipedrive.com/v1/notes" && p?.value(forHTTPHeaderField: "x-api-token") == "tok"),
            ("CRM: no token means no request", hubspotRequest(m, token: "") == nil && pipedriveRequest(m, token: "") == nil),
        ]
    }
}

struct ShareCRMSection: View {
    @State private var hub = ShareSecrets.get(ShareCRM.hubspotKey)
    @State private var pipe = ShareSecrets.get(ShareCRM.pipedriveKey)
    @State private var status = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("CRM (your own token)").font(.headline)
            Text("Pushes a call's summary as an unattached note. HubSpot: a private app token with notes write access. Pipedrive: your API token. Untested against live accounts.")
                .font(.callout).foregroundStyle(.secondary)
            SecureField("HubSpot private app token", text: $hub).textFieldStyle(.roundedBorder)
                .onChange(of: hub) { _, v in ShareSecrets.set(v, ShareCRM.hubspotKey) }
            SecureField("Pipedrive API token", text: $pipe).textFieldStyle(.roundedBorder)
                .onChange(of: pipe) { _, v in ShareSecrets.set(v, ShareCRM.pipedriveKey) }
            HStack {
                Button("Push latest call to HubSpot") { push { ShareCRM.hubspotRequest($0, token: hub) } }.disabled(hub.isEmpty)
                Button("Push latest call to Pipedrive") { push { ShareCRM.pipedriveRequest($0, token: pipe) } }.disabled(pipe.isEmpty)
            }
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
        }
    }
    private func push(_ make: @escaping (ShareMeeting) -> URLRequest?) {
        guard let meeting = Database.shared.meetings().first(where: { $0.status == "done" }) else { status = "No finished call yet."; return }
        let m = ShareSender.load(meeting)
        guard let req = make(m) else { status = "Missing token."; return }
        status = "Sending \"\(m.title)\"…"
        Task { let s = await ShareCRM.send(req); await MainActor.run { status = s } }
    }
}
