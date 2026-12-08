import Foundation

/// When a recording should stop by itself. Pure so it can be tested.
enum AutoStopPolicy {
    /// Stop after this long with no speech from anyone (manual sessions included).
    static let silenceLimit: TimeInterval = 10 * 60

    static func shouldStopForSilence(lastSpeech: Date, now: Date) -> Bool {
        now.timeIntervalSince(lastSpeech) >= silenceLimit
    }

    static func tests() -> [(String, Bool)] {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        return [
            ("AutoStop: 9 minutes of quiet keeps recording", !shouldStopForSilence(lastSpeech: t0, now: t0.addingTimeInterval(9 * 60))),
            ("AutoStop: 10 minutes of quiet stops", shouldStopForSilence(lastSpeech: t0, now: t0.addingTimeInterval(10 * 60))),
            ("AutoStop: speech resets the clock", !shouldStopForSilence(lastSpeech: t0.addingTimeInterval(9 * 60), now: t0.addingTimeInterval(15 * 60))),
        ]
    }
}
