import Foundation
import Darwin

// Local REST + MCP server for other AI tools. Listens on 127.0.0.1 only,
// requires a bearer token on every request, and is read-only unless the user
// turns writes on.

struct ShareHTTPRequest {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String] // lowercased names
    var body: Data
}

struct ShareHTTPResponse {
    var status: Int
    var contentType: String = "application/json"
    var body: Data

    static func json(_ status: Int, _ object: [String: Any]) -> ShareHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return ShareHTTPResponse(status: status, body: data)
    }
    static func error(_ status: Int, _ message: String) -> ShareHTTPResponse {
        json(status, ["error": message])
    }
}

/// What the API reads and writes. The real one wraps Database; tests use a fake.
protocol ShareDataSource: AnyObject {
    func allMeetings() -> [ShareMeeting]
    func setSummary(id: Int64, summary: String) -> Bool
    func setTitle(id: Int64, title: String) -> Bool
    func agentBrief() -> String
    func templates() -> [[String: String]]
    func folders() -> [[String: String]]
    func createFolder(name: String) -> String?
    func trashMeeting(id: Int64) -> Bool
    func importTranscript(text: String, title: String) -> String?
}

extension ShareDataSource {
    func templates() -> [[String: String]] { [] }
    func folders() -> [[String: String]] { [] }
    func createFolder(name: String) -> String? { nil }
    func trashMeeting(id: Int64) -> Bool { false }
    func importTranscript(text: String, title: String) -> String? { nil }
    func agentBrief() -> String { AgentBrief.build(meetings: allMeetings(), profile: PeopleProfile()) }
}

struct ShareServerConfig {
    var token: String
    var readOnly: Bool
}

enum ShareAPI {
    static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = x.count ^ y.count
        for i in 0..<max(x.count, y.count) {
            let p: UInt8 = i < x.count ? x[i] : 0
            let q: UInt8 = i < y.count ? y[i] : 0
            diff |= Int(p ^ q)
        }
        return diff == 0
    }

    static func hostIsLocal(_ host: String) -> Bool {
        var h = host.lowercased()
        if h.hasPrefix("[") { // [::1]:port
            if let close = h.firstIndex(of: "]") { h = String(h[h.startIndex...close]) }
        } else if let colon = h.firstIndex(of: ":") {
            h = String(h[h.startIndex..<colon])
        }
        return h == "127.0.0.1" || h == "localhost" || h == "[::1]"
    }

    static func originIsLocal(_ origin: String) -> Bool {
        guard let u = URL(string: origin), let host = u.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    static func handle(_ req: ShareHTTPRequest, source: ShareDataSource, config: ShareServerConfig) -> ShareHTTPResponse {
        // Block DNS-rebinding and browser cross-site calls.
        if let host = req.headers["host"], !hostIsLocal(host) { return .error(403, "forbidden host") }
        if let origin = req.headers["origin"], !originIsLocal(origin) { return .error(403, "forbidden origin") }
        let auth = req.headers["authorization"] ?? ""
        guard auth.hasPrefix("Bearer "), !config.token.isEmpty,
              constantTimeEquals(String(auth.dropFirst(7)), config.token) else {
            return .error(401, "missing or invalid token")
        }
        let parts = req.path.split(separator: "/").map(String.init)
        let m = req.method
        if m == "GET", parts == ["health"] {
            return .json(200, ["ok": true, "read_only": config.readOnly])
        }
        if m == "GET", parts == ["api", "meetings"] {
            let q = (req.query["q"] ?? "").trimmingCharacters(in: .whitespaces)
            let list = q.isEmpty ? source.allMeetings() : search(source.allMeetings(), q)
            return .json(200, ["meetings": list.map(summaryObject)])
        }
        if m == "GET", parts == ["api", "search"] {
            let q = (req.query["q"] ?? "").trimmingCharacters(in: .whitespaces)
            if q.isEmpty { return .error(400, "q is required") }
            return .json(200, ["meetings": search(source.allMeetings(), q).map(summaryObject)])
        }
        if m == "GET", parts.count == 3, parts[0] == "api", parts[1] == "meetings" {
            guard let id = Int64(parts[2]), let found = source.allMeetings().first(where: { $0.id == id }) else { return .error(404, "not found") }
            return .json(200, ["meeting": fullObject(found)])
        }
        if m == "POST", parts.count == 4, parts[0] == "api", parts[1] == "meetings", parts[3] == "summary" || parts[3] == "title" {
            if config.readOnly { return .error(403, "read-only mode") }
            guard let id = Int64(parts[2]), source.allMeetings().contains(where: { $0.id == id }) else { return .error(404, "not found") }
            guard let obj = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any], let text = obj["text"] as? String else {
                return .error(400, "body must be JSON with a text field")
            }
            let ok = parts[3] == "summary" ? source.setSummary(id: id, summary: text) : source.setTitle(id: id, title: text)
            return ok ? .json(200, ["ok": true]) : .error(500, "update failed")
        }
        if parts == ["mcp"] {
            return m == "POST" ? MCP.handle(body: req.body, source: source, config: config) : .error(405, "use POST")
        }
        return .error(404, "no such route")
    }

    static func summaryObject(_ m: ShareMeeting) -> [String: Any] {
        [
            "id": m.id, "title": m.title, "date": ShareFormat.iso(m.startedAt),
            "source": m.appName, "people": m.people, "companies": m.orgs,
            "summary": String(m.summary.prefix(600)),
        ]
    }

    static func fullObject(_ m: ShareMeeting) -> [String: Any] {
        var o = summaryObject(m)
        o["summary"] = m.summary
        o["action_items"] = m.actionItems
        o["transcript"] = m.segments.map { ["t": $0.t, "speaker": $0.channel, "text": $0.text] as [String: Any] }
        return o
    }

    /// Plain keyword match over title, summary, people and transcript, best first.
    static func search(_ list: [ShareMeeting], _ query: String) -> [ShareMeeting] {
        let words = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if words.isEmpty { return [] }
        var scored: [(ShareMeeting, Int)] = []
        for m in list {
            let title = m.title.lowercased()
            let summary = m.summary.lowercased()
            let people = m.people.joined(separator: " ").lowercased()
            let transcript = m.segments.map { $0.text }.joined(separator: " ").lowercased()
            var score = 0
            for w in words {
                if title.contains(w) { score += 5 }
                if people.contains(w) { score += 3 }
                if summary.contains(w) { score += 2 }
                if transcript.contains(w) { score += 1 }
            }
            if score > 0 { scored.append((m, score)) }
        }
        scored.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.startedAt > $1.0.startedAt }
        return scored.map { $0.0 }
    }
}

/// Model Context Protocol over plain HTTP POST (JSON-RPC, JSON responses).
enum MCP {
    static func handle(body: Data, source: ShareDataSource, config: ShareServerConfig) -> ShareHTTPResponse {
        guard let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], let method = obj["method"] as? String else {
            return rpcError(nil, -32700, "parse error")
        }
        let id = obj["id"]
        if method.hasPrefix("notifications/") { return ShareHTTPResponse(status: 202, contentType: "text/plain", body: Data()) }
        let params = obj["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? "2025-03-26"
            return rpcResult(id, [
                "protocolVersion": version,
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "cedarnotes", "version": "1.0"],
            ])
        case "ping":
            return rpcResult(id, [String: Any]())
        case "tools/list":
            return rpcResult(id, ["tools": toolList(readOnly: config.readOnly)])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            return rpcResult(id, call(name, args, source: source, config: config))
        default:
            return rpcError(id, -32601, "method not found")
        }
    }

    static func tool(_ name: String, _ description: String, _ props: [String: Any], required: [String]) -> [String: Any] {
        ["name": name, "description": description, "inputSchema": ["type": "object", "properties": props, "required": required] as [String: Any]]
    }

    static func toolList(readOnly: Bool) -> [[String: Any]] {
        var tools: [[String: Any]] = [
            tool("list_meetings", "List recorded calls, newest first.", ["limit": ["type": "integer", "description": "Max results, default 20"]], required: []),
            tool("search_meetings", "Search calls by keyword across titles, summaries, people and transcripts.", ["query": ["type": "string"]], required: ["query"]),
            tool("get_meeting", "Get one call with summary, action items and transcript.", ["id": ["type": "integer"]], required: ["id"]),
            tool("get_agent_brief", "A brief of who the user is, who they work with and what they work on, built from their calls on this Mac.", [String: Any](), required: []),
            tool("list_templates", "List the note templates (built in and custom).", [String: Any](), required: []),
            tool("list_folders", "List the folders.", [String: Any](), required: []),
            tool("get_transcript", "Get only the transcript of one call.", ["id": ["type": "integer"]], required: ["id"]),
            tool("search_transcripts", "Search only what was said in calls. Returns matching lines with the call and time.", ["query": ["type": "string"], "limit": ["type": "integer"]], required: ["query"]),
        ]
        if !readOnly {
            tools.append(tool("import_transcript", "Add a call from transcript text (WebVTT, SRT, Teams or plain text). Nothing leaves this Mac.", ["text": ["type": "string"], "title": ["type": "string"]], required: ["text"]))
            tools.append(tool("create_folder", "Create a folder.", ["name": ["type": "string"]], required: ["name"]))
            tools.append(tool("delete_meeting", "Move a call to Trash (restorable from the app).", ["id": ["type": "integer"]], required: ["id"]))
            tools.append(tool("set_title", "Rename a call.", ["id": ["type": "integer"], "text": ["type": "string"]], required: ["id", "text"]))
            tools.append(tool("set_summary", "Replace the summary of a call.", ["id": ["type": "integer"], "text": ["type": "string"]], required: ["id", "text"]))
        }
        return tools
    }

    static func call(_ name: String, _ args: [String: Any], source: ShareDataSource, config: ShareServerConfig) -> [String: Any] {
        func text(_ s: String, error: Bool = false) -> [String: Any] {
            ["content": [["type": "text", "text": s]], "isError": error]
        }
        func jsonText(_ o: [String: Any]) -> String {
            let d = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .prettyPrinted])) ?? Data("{}".utf8)
            return String(data: d, encoding: .utf8) ?? "{}"
        }
        func intArg(_ key: String) -> Int64? {
            if let n = args[key] as? Int { return Int64(n) }
            if let n = args[key] as? Int64 { return n }
            if let d = args[key] as? Double { return Int64(d) }
            if let s = args[key] as? String { return Int64(s) }
            return nil
        }
        switch name {
        case "list_meetings":
            let limit = Int(intArg("limit") ?? 20)
            let list = Array(source.allMeetings().prefix(max(1, min(limit, 200))))
            return text(jsonText(["meetings": list.map(ShareAPI.summaryObject)]))
        case "search_meetings":
            guard let q = args["query"] as? String, !q.isEmpty else { return text("query is required", error: true) }
            return text(jsonText(["meetings": Array(ShareAPI.search(source.allMeetings(), q).prefix(20)).map(ShareAPI.summaryObject)]))
        case "get_meeting":
            guard let id = intArg("id"), let m = source.allMeetings().first(where: { $0.id == id }) else { return text("meeting not found", error: true) }
            return text(jsonText(ShareAPI.fullObject(m)))
        case "list_templates":
            return text(jsonText(["templates": source.templates()]))
        case "list_folders":
            return text(jsonText(["folders": source.folders()]))
        case "import_transcript":
            if config.readOnly { return text("The local server is in read-only mode.", error: true) }
            guard let t = args["text"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text("text is required", error: true) }
            if let result = source.importTranscript(text: t, title: args["title"] as? String ?? "") { return text(result) }
            return text("Could not import: no speech found, or a call with that title and date already exists.", error: true)
        case "create_folder":
            if config.readOnly { return text("The local server is in read-only mode.", error: true) }
            guard let n = args["name"] as? String, !n.trimmingCharacters(in: .whitespaces).isEmpty else { return text("name is required", error: true) }
            if let id = source.createFolder(name: n) { return text("Folder created: \(id)") }
            return text("Could not create the folder.", error: true)
        case "delete_meeting":
            if config.readOnly { return text("The local server is in read-only mode.", error: true) }
            guard let id = intArg("id") else { return text("id is required", error: true) }
            return source.trashMeeting(id: id) ? text("Moved to Trash.") : text("Could not move that call to Trash.", error: true)
        case "get_agent_brief":
            return text(source.agentBrief())
        case "get_transcript":
            guard let id = intArg("id"), let m = source.allMeetings().first(where: { $0.id == id }) else { return text("meeting not found", error: true) }
            return text(jsonText(["id": m.id, "title": m.title, "transcript": m.segments.map { ["t": $0.t, "speaker": $0.channel, "text": $0.text] as [String: Any] }]))
        case "search_transcripts":
            guard let q = args["query"] as? String, !q.trimmingCharacters(in: .whitespaces).isEmpty else { return text("query is required", error: true) }
            let words = q.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            let limit = max(1, min(Int(intArg("limit") ?? 20), 100))
            var hits: [[String: Any]] = []
            outer: for m in source.allMeetings() {
                for seg in m.segments where words.allSatisfy({ seg.text.lowercased().contains($0) }) {
                    hits.append(["meeting_id": m.id, "title": m.title, "date": ShareFormat.iso(m.startedAt), "t": seg.t, "speaker": seg.channel, "text": seg.text])
                    if hits.count >= limit { break outer }
                }
            }
            return text(jsonText(["matches": hits]))
        case "set_title":
            if config.readOnly { return text("The local server is in read-only mode.", error: true) }
            guard let id = intArg("id"), let t = args["text"] as? String, !t.isEmpty else { return text("id and text are required", error: true) }
            return source.setTitle(id: id, title: t) ? text("Title updated.") : text("Update failed.", error: true)
        case "set_summary":
            if config.readOnly { return text("The local server is in read-only mode.", error: true) }
            guard let id = intArg("id"), let t = args["text"] as? String else { return text("id and text are required", error: true) }
            return source.setSummary(id: id, summary: t) ? text("Summary updated.") : text("Update failed.", error: true)
        default:
            return text("unknown tool", error: true)
        }
    }

    static func rpcResult(_ id: Any?, _ result: [String: Any]) -> ShareHTTPResponse {
        .json(200, ["jsonrpc": "2.0" as Any, "id": (id ?? NSNull()) as Any, "result": result as Any])
    }
    static func rpcError(_ id: Any?, _ code: Int, _ message: String) -> ShareHTTPResponse {
        .json(200, ["jsonrpc": "2.0" as Any, "id": (id ?? NSNull()) as Any, "error": ["code": code, "message": message] as [String: Any]])
    }
}

/// Tiny blocking HTTP/1.1 server on a loopback socket.
final class ShareHTTPServer {
    private var listenFD: Int32 = -1
    private(set) var port: UInt16 = 0
    private let lock = NSLock()
    private var running = false
    private var doneSem: DispatchSemaphore? = nil
    private var handler: (ShareHTTPRequest) -> ShareHTTPResponse = { _ in .error(500, "no handler") }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Pass 0 for any free port. Returns false when the port is taken.
    func start(port requested: UInt16, handler: @escaping (ShareHTTPRequest) -> ShareHTTPResponse) -> Bool {
        stop()
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { return false }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = requested.bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(0x7F000001).bigEndian)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if bound != 0 || listen(fd, 16) != 0 { close(fd); return false }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        listenFD = fd
        port = UInt16(bigEndian: actual.sin_port)
        self.handler = handler
        let sem = DispatchSemaphore(value: 0)
        doneSem = sem
        lock.lock(); running = true; lock.unlock()
        let thread = Thread { [weak self] in self?.acceptLoop(fd) }
        thread.name = "cedarnotes-share-server"
        thread.start()
        return true
    }

    func stop() {
        lock.lock()
        let was = running
        running = false
        lock.unlock()
        if was, let sem = doneSem { _ = sem.wait(timeout: .now() + 2) }
    }

    private func acceptLoop(_ fd: Int32) {
        while isRunning {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let n = poll(&pfd, 1, 300)
            if n <= 0 { continue }
            let client = accept(fd, nil, nil)
            if client < 0 { continue }
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            let h = handler
            DispatchQueue.global(qos: .utility).async { ShareHTTPServer.serve(client, handler: h) }
        }
        close(fd)
        doneSem?.signal()
    }

    static func serve(_ client: Int32, handler: (ShareHTTPRequest) -> ShareHTTPResponse) {
        defer { close(client) }
        guard let req = readRequest(client) else {
            writeResponse(client, .error(400, "bad request"))
            return
        }
        writeResponse(client, handler(req))
    }

    static func readRequest(_ fd: Int32) -> ShareHTTPRequest? {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        let sep = Data("\r\n\r\n".utf8)
        var headerEnd: Range<Data.Index>? = nil
        while headerEnd == nil {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { return nil }
            data.append(buf, count: n)
            headerEnd = data.range(of: sep)
            if data.count > 32 * 1024, headerEnd == nil { return nil }
        }
        guard let end = headerEnd, let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return nil }
        return parse(head: head, bodyStart: data[end.upperBound...], fd: fd)
    }

    private static func parse(head: String, bodyStart: Data, fd: Int32) -> ShareHTTPRequest? {
        let lines = head.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let pieces = first.split(separator: " ")
        guard pieces.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            if let c = l.firstIndex(of: ":") {
                headers[String(l[l.startIndex..<c]).lowercased()] = String(l[l.index(after: c)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        if length < 0 || length > 1_000_000 { return nil }
        var body = Data(bodyStart)
        var buf = [UInt8](repeating: 0, count: 8192)
        while body.count < length {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { return nil }
            body.append(buf, count: n)
        }
        if body.count > length { body = body.prefix(length) }
        let target = String(pieces[1])
        var path = target
        var query: [String: String] = [:]
        if let q = target.firstIndex(of: "?") {
            path = String(target[target.startIndex..<q])
            for pair in target[target.index(after: q)...].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let k = String(kv[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[0])
                let v = kv.count > 1 ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[1])) : ""
                query[k] = v
            }
        }
        return ShareHTTPRequest(method: String(pieces[0]).uppercased(), path: path.removingPercentEncoding ?? path, query: query, headers: headers, body: body)
    }

    static func writeResponse(_ fd: Int32, _ r: ShareHTTPResponse) {
        let reasons = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 500: "Internal Server Error"]
        var head = "HTTP/1.1 \(r.status) \(reasons[r.status] ?? "Status")\r\n"
        head += "Content-Type: \(r.contentType)\r\nContent-Length: \(r.body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        var out = Data(head.utf8)
        out.append(r.body)
        out.withUnsafeBytes { raw in
            guard var p = raw.baseAddress else { return }
            var left = raw.count
            while left > 0 {
                let n = write(fd, p, left)
                if n <= 0 { break }
                p = p.advanced(by: n)
                left -= n
            }
        }
    }
}
