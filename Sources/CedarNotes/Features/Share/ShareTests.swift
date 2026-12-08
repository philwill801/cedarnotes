import Foundation

final class FakeShareSource: ShareDataSource {
    var meetings: [ShareMeeting]
    init(_ m: [ShareMeeting]) { meetings = m }
    func allMeetings() -> [ShareMeeting] { meetings }
    func setSummary(id: Int64, summary: String) -> Bool {
        guard let i = meetings.firstIndex(where: { $0.id == id }) else { return false }
        meetings[i].summary = summary
        return true
    }
    func setTitle(id: Int64, title: String) -> Bool {
        guard let i = meetings.firstIndex(where: { $0.id == id }) else { return false }
        meetings[i].title = title
        return true
    }
}

enum ShareTests {
    static func seeded() -> [ShareMeeting] {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        return [
            ShareMeeting(id: 1, title: "Acme, kickoff \"Q1\"", appName: "Zoom", startedAt: t, endedAt: t.addingTimeInterval(1800),
                         summary: "## Summary\n- Pricing talk\n\n## Action items\n- Send quote to Jane\n- [ ] Book demo\n- [x] Share deck",
                         segments: [ExportSegment(t: 5, channel: "You", text: "Hello, welcome\nto the call"), ExportSegment(t: 12, channel: "Jane Doe", text: "=SUM(A1) thanks")],
                         people: ["Jane Doe"], orgs: ["Acme"]),
            ShareMeeting(id: 2, title: "Dentist follow-up", appName: "Manual", startedAt: t.addingTimeInterval(-86400), endedAt: nil,
                         summary: "Cleaning scheduled.", segments: [ExportSegment(t: 1, channel: "You", text: "teeth")], people: [], orgs: []),
        ]
    }

    static func request(_ method: String, _ path: String, token: String?, body: String = "", host: String = "127.0.0.1:8765", extra: [String: String] = [:]) -> ShareHTTPRequest {
        var h: [String: String] = ["host": host]
        if let token { h["authorization"] = "Bearer " + token }
        for (k, v) in extra { h[k] = v }
        var query: [String: String] = [:]
        var p = path
        if let q = path.firstIndex(of: "?") {
            p = String(path[path.startIndex..<q])
            for pair in path[path.index(after: q)...].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2 { query[String(kv[0])] = String(kv[1]) }
            }
        }
        return ShareHTTPRequest(method: method, path: p, query: query, headers: h, body: Data(body.utf8))
    }

    static func jsonObject(_ r: ShareHTTPResponse) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any]) ?? [:]
    }

    /// Real socket round trip: URLSession against the loopback server.
    static func roundTrip(port: UInt16, path: String, token: String?, method: String = "GET", body: String = "") -> Int {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { return -1 }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 8
        if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if !body.isEmpty { req.httpBody = Data(body.utf8); req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let sem = DispatchSemaphore(value: 0)
        var status = -1
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 10)
        return status
    }

    @MainActor static func run() -> [(String, Bool)] {
        var r: [(String, Bool)] = []
        let meetings = seeded()
        let m = meetings[0]

        // Action items
        r.append(("Action items: bullets under the heading plus open checkboxes", m.actionItems == ["Send quote to Jane", "Book demo"]))

        // CSV
        do {
            r.append(("CSV field quotes commas, quotes and newlines", ShareCSV.field("a,b") == "\"a,b\"" && ShareCSV.field("say \"hi\"") == "\"say \"\"hi\"\"\"" && ShareCSV.field("l1\nl2") == "\"l1\nl2\"" && ShareCSV.field("plain") == "plain"))
            r.append(("CSV defuses spreadsheet formulas but keeps normal dashes", ShareCSV.field("=SUM(A1)") == "'=SUM(A1)" && ShareCSV.field("@cmd") == "'@cmd" && ShareCSV.field("- bullet") == "- bullet"))
            let rows = ShareCSV.parse(ShareCSV.meetings(meetings))
            r.append(("CSV calls file round-trips title with comma and quotes", rows.count == 3 && rows[1][1] == "Acme, kickoff \"Q1\"" && rows[0].count == rows[1].count && rows[1][0] == "1"))
            let t = ShareCSV.parse(ShareCSV.transcripts(meetings))
            r.append(("CSV transcript keeps embedded newline in one cell", t.count == 4 && t[1][5] == "Hello, welcome\nto the call" && t[2][5] == "'=SUM(A1) thanks"))
        }

        // PDF
        do {
            let pdf = SharePDF.data([m], includeTranscript: true)
            r.append(("PDF is non-empty, starts with %PDF and has a page", pdf.count > 500 && String(data: pdf.prefix(5), encoding: .ascii) == "%PDF-" && SharePDF.pageCount(pdf) >= 1))
            var long = m
            long.segments = (0..<400).map { ExportSegment(t: Double($0), channel: "You", text: "This is transcript line number \($0) with some filler words to take up space.") }
            let big = SharePDF.data([long], includeTranscript: true)
            r.append(("Long transcript paginates to several PDF pages", SharePDF.pageCount(big) > 3))
        }

        // Markdown reuse
        r.append(("Markdown export contains title and summary", NotesExporter.markdown(m.exportMeeting).contains("## Summary") && NotesExporter.markdown(m.exportMeeting).contains("Pricing talk")))

        // Payloads
        do {
            let slack = SharePayloads.slack(m)
            let blocks = slack["blocks"] as? [[String: Any]] ?? []
            let slackJSON = SharePayloads.json(slack).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            r.append(("Slack payload has fallback text, header block and action items", (slack["text"] as? String)?.contains("Acme") == true && blocks.count >= 3 && slackJSON.contains("Send quote to Jane")))
            r.append(("Slack escapes angle brackets and ampersands", SharePayloads.slackEscape("a<b>&c") == "a&lt;b&gt;&amp;c"))
            let hook = SharePayloads.webhook(m, includeTranscript: false)
            let meet = hook["meeting"] as? [String: Any] ?? [:]
            r.append(("Webhook payload: event, id, action items, no transcript by default", hook["event"] as? String == "meeting.finished" && meet["id"] as? Int64 == 1 && (meet["action_items"] as? [String])?.count == 2 && meet["transcript"] == nil))
            let withT = SharePayloads.webhook(m, includeTranscript: true)
            r.append(("Webhook payload includes transcript when asked", ((withT["meeting"] as? [String: Any])?["transcript"] as? [[String: Any]])?.count == 2))
            let page = SharePayloads.notionPage(m, parentId: "abc", parentIsDatabase: false, titleProperty: "Name", includeTranscript: false)
            let parent = page["parent"] as? [String: Any] ?? [:]
            let props = page["properties"] as? [String: Any] ?? [:]
            r.append(("Notion page payload: page parent, title property, children", parent["page_id"] as? String == "abc" && props["title"] != nil && ((page["children"] as? [[String: Any]])?.count ?? 0) >= 4))
            let db = SharePayloads.notionPage(m, parentId: "dbid", parentIsDatabase: true, titleProperty: "Call", includeTranscript: false)
            r.append(("Notion database payload uses database_id and the title column", (db["parent"] as? [String: Any])?["database_id"] as? String == "dbid" && (db["properties"] as? [String: Any])?["Call"] != nil))
            let chunks = SharePayloads.chunks(String(repeating: "x", count: 5000) + "\nshort", size: 1900)
            r.append(("Notion text chunks stay under the 2000 limit", chunks.allSatisfy { $0.count <= 1900 } && chunks.count >= 3))
            r.append(("Webhook URL check: https yes, plain http only for localhost", SharePayloads.isAllowedWebhookURL("https://hooks.example.com/x") && !SharePayloads.isAllowedWebhookURL("http://example.com/x") && SharePayloads.isAllowedWebhookURL("http://127.0.0.1:9000/x") && !SharePayloads.isAllowedWebhookURL("file:///etc/passwd")))
        }

        // API handler
        do {
            let src = FakeShareSource(seeded())
            let cfg = ShareServerConfig(token: "secret-token", readOnly: true)
            r.append(("API: missing token gives 401", ShareAPI.handle(request("GET", "/api/meetings", token: nil), source: src, config: cfg).status == 401))
            r.append(("API: wrong token gives 401", ShareAPI.handle(request("GET", "/api/meetings", token: "nope"), source: src, config: cfg).status == 401))
            let ok = ShareAPI.handle(request("GET", "/api/meetings", token: "secret-token"), source: src, config: cfg)
            r.append(("API: valid token lists meetings", ok.status == 200 && (jsonObject(ok)["meetings"] as? [Any])?.count == 2))
            let one = ShareAPI.handle(request("GET", "/api/meetings/1", token: "secret-token"), source: src, config: cfg)
            r.append(("API: one meeting includes transcript and action items", one.status == 200 && String(data: one.body, encoding: .utf8)?.contains("Book demo") == true))
            r.append(("API: unknown meeting gives 404", ShareAPI.handle(request("GET", "/api/meetings/99", token: "secret-token"), source: src, config: cfg).status == 404))
            let found = ShareAPI.handle(request("GET", "/api/search?q=pricing", token: "secret-token"), source: src, config: cfg)
            r.append(("API: search finds the right meeting first", ((jsonObject(found)["meetings"] as? [[String: Any]])?.first?["id"] as? Int64) == 1))
            let blocked = ShareAPI.handle(request("POST", "/api/meetings/1/summary", token: "secret-token", body: "{\"text\":\"new\"}"), source: src, config: cfg)
            r.append(("API: read-only mode blocks writes with 403 and changes nothing", blocked.status == 403 && src.meetings[0].summary.contains("Pricing talk")))
            let rw = ShareServerConfig(token: "secret-token", readOnly: false)
            let wrote = ShareAPI.handle(request("POST", "/api/meetings/1/summary", token: "secret-token", body: "{\"text\":\"new summary\"}"), source: src, config: rw)
            r.append(("API: write mode updates the summary", wrote.status == 200 && src.meetings[0].summary == "new summary"))
            r.append(("API: foreign Host header is refused (DNS rebinding)", ShareAPI.handle(request("GET", "/health", token: "secret-token", host: "evil.example.com"), source: src, config: cfg).status == 403))
            r.append(("API: cross-site Origin is refused", ShareAPI.handle(request("GET", "/health", token: "secret-token", extra: ["origin": "https://evil.example.com"]), source: src, config: cfg).status == 403))
            r.append(("API: constant-time compare behaves", ShareAPI.constantTimeEquals("abc", "abc") && !ShareAPI.constantTimeEquals("abc", "abd") && !ShareAPI.constantTimeEquals("abc", "abcd")))
        }

        // MCP
        do {
            let src = FakeShareSource(seeded())
            let ro = ShareServerConfig(token: "t", readOnly: true)
            let rw = ShareServerConfig(token: "t", readOnly: false)
            func rpc(_ body: String, _ cfg: ShareServerConfig) -> [String: Any] {
                jsonObject(ShareAPI.handle(request("POST", "/mcp", token: "t", body: body), source: src, config: cfg))
            }
            let initR = rpc("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-03-26\"}}", ro)
            r.append(("MCP initialize returns server info", ((initR["result"] as? [String: Any])?["serverInfo"] as? [String: Any])?["name"] as? String == "cedarnotes"))
            let listRO = ((rpc("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}", ro)["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
            let listRW = ((rpc("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}", rw)["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
            r.append(("MCP tool list hides set_summary in read-only mode", listRO.count == 8 && listRW.count == 13))
            let get = rpc("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"get_meeting\",\"arguments\":{\"id\":1}}}", ro)
            r.append(("MCP get_meeting returns the call", ((get["result"] as? [String: Any])?["isError"] as? Bool) == false && String(data: (try? JSONSerialization.data(withJSONObject: get)) ?? Data(), encoding: .utf8)?.contains("Acme") == true))
            let set = rpc("{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"set_summary\",\"arguments\":{\"id\":1,\"text\":\"x\"}}}", ro)
            r.append(("MCP set_summary is refused in read-only mode", ((set["result"] as? [String: Any])?["isError"] as? Bool) == true && src.meetings[0].summary.contains("Pricing talk")))
            let tr = rpc("{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"get_transcript\",\"arguments\":{\"id\":1}}}", ro)
            r.append(("MCP get_transcript works", ((tr["result"] as? [String: Any])?["isError"] as? Bool) == false))
            let st = rpc("{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"tools/call\",\"params\":{\"name\":\"search_transcripts\",\"arguments\":{\"query\":\"zzqqnomatch\"}}}", ro)
            r.append(("MCP search_transcripts runs and finds nothing for nonsense", ((st["result"] as? [String: Any])?["isError"] as? Bool) == false))
            let ti = rpc("{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/call\",\"params\":{\"name\":\"set_title\",\"arguments\":{\"id\":1,\"text\":\"New name\"}}}", ro)
            r.append(("MCP set_title is refused in read-only mode", ((ti["result"] as? [String: Any])?["isError"] as? Bool) == true))
            let ti2 = rpc("{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"tools/call\",\"params\":{\"name\":\"set_title\",\"arguments\":{\"id\":1,\"text\":\"New name\"}}}", rw)
            r.append(("MCP set_title renames when writes are on", ((ti2["result"] as? [String: Any])?["isError"] as? Bool) == false && src.meetings[0].title == "New name"))
            let sig = WebhookSigning.signature(secret: "k", timestamp: "1", body: Data("{}".utf8))
            r.append(("Webhook signature is 64 hex characters and depends on the secret", sig.count == 64 && sig != WebhookSigning.signature(secret: "j", timestamp: "1", body: Data("{}".utf8))))
            let ab = rpc("{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"get_agent_brief\",\"arguments\":{}}}", ro)
            r.append(("MCP get_agent_brief answers", ((ab["result"] as? [String: Any])?["isError"] as? Bool) == false))
            let many = (0..<4).map { i in ShareMeeting(id: Int64(i), title: "Roadmap review", appName: "Zoom", startedAt: Date(), endedAt: nil, summary: "Discussed roadmap planning and pricing", segments: [], people: ["Ana Cruz", "Bo Lee"], orgs: ["Acme Corp"]) }
            let brief = AgentBrief.build(meetings: many, profile: PeopleProfile(role: "Founder", company: "", glossary: "", style: "concise", length: "medium"))
            r.append(("Agent brief lists relationships, companies, topics and the role", brief.contains("Ana Cruz (4 calls)") && brief.contains("Acme Corp") && brief.contains("roadmap") && brief.contains("Role: Founder")))
            r.append(("Agent brief refuses to guess with fewer than 3 calls", AgentBrief.build(meetings: Array(many.prefix(2)), profile: PeopleProfile()).contains("Not enough calls")))
            let imp = rpc("{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{\"name\":\"import_transcript\",\"arguments\":{\"text\":\"hello\"}}}", ro)
            r.append(("MCP import_transcript is refused in read-only mode", ((imp["result"] as? [String: Any])?["isError"] as? Bool) == true))
            let noToken = ShareAPI.handle(request("POST", "/mcp", token: nil, body: "{}"), source: src, config: ro)
            r.append(("MCP endpoint needs the token too", noToken.status == 401))
        }

        // Live socket round trip
        do {
            let src = FakeShareSource(seeded())
            let server = ShareHTTPServer()
            let started = server.start(port: 0) { req in
                ShareAPI.handle(req, source: src, config: ShareServerConfig(token: "tok", readOnly: true))
            }
            r.append(("Local server starts on a loopback port", started && server.port > 0))
            if started {
                let port = server.port
                r.append(("Server round trip: valid token gives 200", roundTrip(port: port, path: "/api/meetings", token: "tok") == 200))
                r.append(("Server round trip: missing token gives 401", roundTrip(port: port, path: "/api/meetings", token: nil) == 401))
                r.append(("Server round trip: read-only write gives 403", roundTrip(port: port, path: "/api/meetings/1/summary", token: "tok", method: "POST", body: "{\"text\":\"x\"}") == 403))
                r.append(("Server round trip: unknown path gives 404", roundTrip(port: port, path: "/nope", token: "tok") == 404))
                server.stop()
                r.append(("Server stops", !server.isRunning))
            }
        }
        return r
    }
}
