import Foundation

/// Pause / resume bookkeeping for a recording. Pure value type so it can be
/// tested without audio. Elapsed time excludes paused time.
struct CaptureClock: Equatable {
    enum Phase: Equatable { case idle, running, paused }

    private(set) var phase: Phase = .idle
    private var runStart: Date?
    private var accumulated: TimeInterval = 0

    mutating func begin(at now: Date) {
        phase = .running
        runStart = now
        accumulated = 0
    }

    mutating func pause(at now: Date) {
        guard phase == .running, let s = runStart else { return }
        accumulated += max(0, now.timeIntervalSince(s))
        runStart = nil
        phase = .paused
    }

    mutating func resume(at now: Date) {
        guard phase == .paused else { return }
        runStart = now
        phase = .running
    }

    mutating func end(at now: Date) {
        if phase == .running { pause(at: now) }
        phase = .idle
    }

    func elapsed(at now: Date) -> TimeInterval {
        if phase == .running, let s = runStart {
            return accumulated + max(0, now.timeIntervalSince(s))
        }
        return accumulated
    }

    static func format(_ t: TimeInterval) -> String {
        let total = max(0, Int(t))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

/// Thread-safe flag read from audio queues. While paused, audio buffers are
/// not handed to the transcribers.
final class CapturePauseGate {
    static let shared = CapturePauseGate()
    private let lock = NSLock()
    private var _paused = false
    var isPaused: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _paused }
        set { lock.lock(); _paused = newValue; lock.unlock() }
    }
}
