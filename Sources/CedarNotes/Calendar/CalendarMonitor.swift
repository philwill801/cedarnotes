import Foundation

/// Polls connected Google Calendar accounts and publishes upcoming events so the
/// menu bar can offer Join & Record. Read-only; runs every 5 minutes.
@MainActor
final class CalendarMonitor: ObservableObject {
    static let shared = CalendarMonitor()

    /// Events in the next 24 hours across all connected accounts, soonest first.
    @Published private(set) var upcoming: [CalendarEvent] = []
    @Published private(set) var accounts: [GoogleAccount] = []
    @Published private(set) var lastError: String = ""

    private var timer: Timer?

    private init() {
        refreshAccounts()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        // First poll shortly after launch, so the menu is warm when the user opens it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.poll() }
    }

    func refreshAccounts() {
        accounts = GoogleCalendar.accounts()
        if accounts.isEmpty { upcoming = [] }
    }

    func poll() {
        let accts = accounts
        guard !accts.isEmpty else { return }
        let window = (from: Date().addingTimeInterval(-900), to: Date().addingTimeInterval(24 * 3600))
        Task {
            var all: [CalendarEvent] = []
            var firstError = ""
            for account in accts {
                do {
                    all += try await GoogleCalendar.events(account: account, from: window.from, to: window.to)
                } catch {
                    if firstError.isEmpty { firstError = "Calendar (\(account.id)): \(error.localizedDescription)" }
                }
            }
            all.sort { $0.start < $1.start }
            self.upcoming = all
            self.lastError = firstError
        }
    }

    /// The event worth offering right now: one happening now or starting within
    /// 15 minutes that we are not already recording.
    func actionableEvent(recordingTitle: String?) -> CalendarEvent? {
        let now = Date()
        return upcoming.first { event in
            event.end > now && event.start < now.addingTimeInterval(900)
        }
    }
}
