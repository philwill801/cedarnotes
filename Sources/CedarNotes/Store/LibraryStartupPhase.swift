/// Launch status is independent from live capture text. No phase except ready
/// may instantiate a database-backed view or arm automatic capture.
enum LibraryStartupPhase: Equatable {
    case opening, waiting, unavailable, recoveryLocked, ready

    func deadlineElapsed() -> Self { self == .opening ? .waiting : self }

    func didFinish(opened: Bool) -> Self {
        guard self == .opening || self == .waiting else { return self }
        return opened ? .ready : .unavailable
    }

    var pill: String {
        switch self {
        case .opening: return "Opening library"
        case .waiting: return "Still opening"
        case .unavailable: return "Library unavailable"
        case .recoveryLocked: return "Recovery code required"
        case .ready: return "Ready"
        }
    }

    var notice: String? {
        switch self {
        case .opening: return "Opening your library…"
        case .waiting: return "CedarNotes is still waiting for the existing library key. If macOS shows a Keychain prompt, review it there, not in CedarNotes. Recording stays off until the library opens."
        case .unavailable: return "CedarNotes could not open your existing library. No recording was started. You can retry the original key in macOS Keychain. Do not reset Keychain or delete your library."
        case .recoveryLocked: return "Enter the CedarNotes recovery code you saved. This is not your Mac password."
        case .ready: return nil
        }
    }
}
