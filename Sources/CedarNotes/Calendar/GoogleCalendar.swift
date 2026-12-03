import Foundation
import AppKit

/// A Google account the user connected in the app, with its OAuth token set.
struct GoogleAccount: Codable, Equatable {
    /// Account label: the primary calendar id (the Gmail address in practice).
    let id: String
    var accessToken: String
    var refreshToken: String
    var expiry: Date
}

/// One calendar event, flattened for the app's use.
struct CalendarEvent: Equatable {
    let id: String
    let accountId: String
    let title: String
    let start: Date
    let end: Date
    /// Join link for the video call, when the event carries one (Meet/Zoom/Teams).
    let joinURL: URL?
    /// Invited people (display name, else tidied email name), excluding you and rooms.
    var attendees: [String] = []
}

/// Google Calendar access: OAuth sign-in (installed-app loopback flow with PKCE),
/// token refresh, and read-only event polling. Read-only scope only.
enum GoogleCalendar {

    enum AuthError: Error, CustomStringConvertible {
        case http(Int, String)
        case badResponse(String)
        case notConfigured

        var description: String {
            switch self {
            case .http(let code, let body): return "Google returned HTTP \(code): \(body.prefix(200))"
            case .badResponse(let why): return why
            case .notConfigured: return "Google sign-in is not configured in this build (no OAuth credentials were injected). Run Scripts/gen-oauth-config.sh with config/oauth-client.json in place, then rebuild."
            }
        }
    }

    // MARK: - Authorization URL (pure, testable)

    /// Build the consent URL for a loopback redirect with PKCE.
    static func authorizationURL(redirectURI: URL, challenge: String, state: String) -> URL {
        var c = URLComponents(url: GoogleOAuthConfig.authURL, resolvingAgainstBaseURL: false)!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: GoogleOAuthConfig.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: GoogleOAuthConfig.scope),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        return c.url!
    }

    // MARK: - Sign-in (interactive; the user does this in the app)

    /// Full sign-in: loopback listener, open the consent page in the browser,
    /// exchange the code, label the account by its primary calendar id, persist
    /// the token set in the Keychain. Any Google account can be added this way;
    /// while the consent screen is in Testing mode the account must be a listed
    /// test user.
    static func signIn() async throws -> GoogleAccount {
        guard GoogleOAuthConfig.isConfigured else { throw AuthError.notConfigured }
        let server = LoopbackServer()
        let redirectURI = try server.start()
        let verifier = PKCE.codeVerifier()
        let url = authorizationURL(
            redirectURI: redirectURI,
            challenge: PKCE.codeChallenge(verifier: verifier),
            state: PKCE.codeVerifier())
        NSWorkspace.shared.open(url)
        let outcome = try await server.waitForCode()
        let code: String
        switch outcome {
        case .code(let c): code = c
        case .error(let message): throw AuthError.badResponse(message)
        }
        var account = try await exchange(code: code, verifier: verifier, redirectURI: redirectURI)
        account = GoogleAccount(
            id: try await primaryCalendarID(accessToken: account.accessToken),
            accessToken: account.accessToken,
            refreshToken: account.refreshToken,
            expiry: account.expiry)
        try save(account)
        return account
    }

    // MARK: - Token exchange / refresh

    static func exchange(code: String, verifier: String, redirectURI: URL) async throws -> GoogleAccount {
        let body = form([
            "client_id": GoogleOAuthConfig.clientID,
            "client_secret": GoogleOAuthConfig.clientSecret,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI.absoluteString,
        ])
        let json = try await post(GoogleOAuthConfig.tokenURL, body: body)
        return GoogleAccount(
            id: "pending",
            accessToken: try required(json, "access_token"),
            refreshToken: try required(json, "refresh_token"),
            expiry: Date().addingTimeInterval((json["expires_in"] as? Double) ?? 3600))
    }

    /// A valid access token for the account, refreshing and re-saving if needed.
    static func validToken(_ account: GoogleAccount) async throws -> GoogleAccount {
        if account.expiry.timeIntervalSinceNow > 120 { return account }
        let body = form([
            "client_id": GoogleOAuthConfig.clientID,
            "client_secret": GoogleOAuthConfig.clientSecret,
            "refresh_token": account.refreshToken,
            "grant_type": "refresh_token",
        ])
        let json = try await post(GoogleOAuthConfig.tokenURL, body: body)
        var refreshed = account
        refreshed.accessToken = try required(json, "access_token")
        refreshed.expiry = Date().addingTimeInterval((json["expires_in"] as? Double) ?? 3600)
        try save(refreshed)
        return refreshed
    }

    // MARK: - Account persistence (Keychain)

    static func save(_ account: GoogleAccount) throws {
        let data = try JSONEncoder.cedar.encode(account)
        guard KeychainStore.save(String(data: data, encoding: .utf8)!, account: account.id) else {
            throw AuthError.badResponse("Could not store the Google token in the Keychain.")
        }
    }

    static func accounts() -> [GoogleAccount] {
        KeychainStore.accounts().compactMap { label in
            guard let raw = KeychainStore.load(account: label),
                  let data = raw.data(using: .utf8),
                  let account = try? JSONDecoder.cedar.decode(GoogleAccount.self, from: data) else { return nil }
            return account
        }
    }

    static func remove(accountID: String) {
        KeychainStore.delete(account: accountID)
    }

    // MARK: - Events

    /// Upcoming events from the account's primary calendar in [from, to).
    static func events(account: GoogleAccount, from: Date, to: Date) async throws -> [CalendarEvent] {
        let fresh = try await validToken(account)
        var c = URLComponents(string: GoogleOAuthConfig.eventsURL)!
        let fmt = ISO8601DateFormatter()
        c.queryItems = [
            URLQueryItem(name: "timeMin", value: fmt.string(from: from)),
            URLQueryItem(name: "timeMax", value: fmt.string(from: to)),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "orderBy", value: "startTime"),
            URLQueryItem(name: "maxResults", value: "50"),
        ]
        var req = URLRequest(url: c.url!)
        req.setValue("Bearer \(fresh.accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw AuthError.badResponse("No HTTP response") }
        guard http.statusCode == 200 else {
            throw AuthError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return try parseEvents(data: data, accountID: fresh.id)
    }

    // MARK: - Parsing (pure, testable)

    static func parseEvents(data: Data, accountID: String) throws -> [CalendarEvent] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            let title = (item["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let start = parseEventTime(item["start"] as? [String: Any])
            let end = parseEventTime(item["end"] as? [String: Any])
            guard let start, let end else { return nil } // skips all-day events (date-only)
            var event = CalendarEvent(
                id: id,
                accountId: accountID,
                title: (title?.isEmpty == false) ? title! : "(no title)",
                start: start,
                end: end,
                joinURL: findJoinURL(item))
            event.attendees = attendeeNames(item)
            return event
        }
    }

    /// Names of the other invitees, for suggesting speaker names after a call.
    static func attendeeNames(_ item: [String: Any]) -> [String] {
        guard let list = item["attendees"] as? [[String: Any]] else { return [] }
        var names: [String] = []
        for a in list {
            if (a["self"] as? Bool) == true || (a["resource"] as? Bool) == true { continue }
            var name = (a["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if name.isEmpty, let email = a["email"] as? String, let local = email.split(separator: "@").first {
                name = local.replacingOccurrences(of: ".", with: " ")
                    .replacingOccurrences(of: "_", with: " ")
                    .split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
            }
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        return names
    }

    private static func parseEventTime(_ dict: [String: Any]?) -> Date? {
        guard let raw = dict?["dateTime"] as? String else { return nil }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fmt.date(from: raw) { return d }
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.date(from: raw)
    }

    /// Find the video-call join link: Google's own hangoutLink, a conferenceData
    /// entry point, or a Zoom/Teams/Meet URL hiding in location/description.
    static func findJoinURL(_ item: [String: Any]) -> URL? {
        if let link = item["hangoutLink"] as? String, let url = URL(string: link) { return url }
        if let conf = item["conferenceData"] as? [String: Any],
           let points = conf["entryPoints"] as? [[String: Any]] {
            for p in points where (p["entryPointType"] as? String) == "video" {
                if let uri = p["uri"] as? String, let url = URL(string: uri) { return url }
            }
        }
        let haystacks = [item["location"], item["description"]].compactMap { $0 as? String }
        let pattern = #"https://[^\s<>"]*(zoom\.us/j/|zoom\.us/my/|teams\.microsoft\.com/l/meetup|teams\.live\.com/meet|meet\.google\.com/|webex\.com/[^\s<>"]*/j\.php)[^\s<>"]*"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        for text in haystacks {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let m = re.firstMatch(in: text, range: range),
               let r = Range(m.range, in: text) {
                return URL(string: String(text[r]))
            }
        }
        return nil
    }

    // MARK: - HTTP helpers

    private static func post(_ url: URL, body: String) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(body.utf8)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw AuthError.badResponse("No HTTP response") }
        guard http.statusCode == 200 else {
            throw AuthError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AuthError.badResponse("Token response was not JSON")
        }
        return json
    }

    private static func form(_ fields: [String: String]) -> String {
        fields.map { key, value in
            let escaped = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
            return "\(key)=\(escaped)"
        }.joined(separator: "&")
    }

    private static func required(_ json: [String: Any], _ key: String) throws -> String {
        guard let v = json[key] as? String, !v.isEmpty else {
            throw AuthError.badResponse("Token response missing \(key)")
        }
        return v
    }

    /// The account's primary calendar id (the Gmail address in practice), used as
    /// the account label so the app needs no extra identity scopes.
    private static func primaryCalendarID(accessToken: String) async throws -> String {
        var req = URLRequest(url: URL(string: GoogleOAuthConfig.calendarListURL)!)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["items"] as? [[String: Any]],
              let primary = items.first(where: { ($0["primary"] as? Bool) == true }),
              let id = primary["id"] as? String else {
            return "google-account"
        }
        return id
    }
}

extension JSONEncoder {
    static var cedar: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }
}

extension JSONDecoder {
    static var cedar: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }
}
