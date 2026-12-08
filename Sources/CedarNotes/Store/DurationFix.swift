import Foundation

/// Call lengths for recordings a quit or crash left open.
enum DurationFix {
    /// Longer than this with a transcript is almost certainly a call left open.
    static let absurd: TimeInterval = 8 * 3600

    static func isAbsurd(started: Date, ended: Date) -> Bool { ended.timeIntervalSince(started) > absurd }

    /// The call ends where its transcript ends (plus a few seconds), or one second in with no transcript.
    static func endForUnfinished(started: Date, lastSegmentT: TimeInterval?) -> Date {
        started.addingTimeInterval((lastSegmentT ?? 0) + (lastSegmentT == nil ? 1 : 5))
    }

    static func tests() -> [(String, Bool)] {
        let s = Date(timeIntervalSince1970: 2_000_000)
        return [
            ("Duration: 101 hours is flagged", isAbsurd(started: s, ended: s.addingTimeInterval(101 * 3600))),
            ("Duration: a 2 hour call is not", !isAbsurd(started: s, ended: s.addingTimeInterval(2 * 3600))),
            ("Duration: unfinished call ends at its last transcript line", endForUnfinished(started: s, lastSegmentT: 1500) == s.addingTimeInterval(1505)),
            ("Duration: unfinished call with no transcript ends right away", endForUnfinished(started: s, lastSegmentT: nil) == s.addingTimeInterval(1)),
        ]
    }
}
