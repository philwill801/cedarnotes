import Foundation

/// OAuth client registration for the CedarNotes desktop app.
///
/// This is a "Desktop app" (installed application) client in the CedarNotes
/// Google Cloud project. Google explicitly treats installed-app client secrets
/// as non-confidential (they ship inside the binary); the consent screen is in
/// Testing mode, so only listed test users can sign in until it is published.
enum GoogleOAuthConfig {
    static let clientID = "162622765276-djk3eee0ecdrdm99vamksg20gvc7vrdh.apps.googleusercontent.com"
    static let clientSecret = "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"
    static let authURL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    static let eventsURL = "https://www.googleapis.com/calendar/v3/calendars/primary/events"
    static let calendarListURL = "https://www.googleapis.com/calendar/v3/users/me/calendarList"
    static let scope = "https://www.googleapis.com/auth/calendar.readonly"
}
