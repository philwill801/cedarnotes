import Foundation

/// When a recording should stop by itself. Pure so it can be tested.
enum AutoStopPolicy {
    /// Stop after this long with no speech from anyone (manual sessions included).
    static let silenceLimit: TimeInterval = 10 * 60

    static func shouldStopForSilence(lastSpeech: Date, now: Date) -> Bool {
        now.timeIntervalSince(lastSpeech) >= silenceLimit
    }

    /// Capture health: a call is being recorded but nothing has been heard yet.
    /// Warn once so a silent failure is noticed during the call, not after it.
    static let noSpeechWarning: TimeInterval = 90
    static func shouldWarnNoCapture(startedAt: Date, lastSpeech: Date, now: Date, alreadyWarned: Bool) -> Bool {
        !alreadyWarned && lastSpeech <= startedAt && now.timeIntervalSince(startedAt) >= noSpeechWarning
    }

    static func tests() -> [(String, Bool)] {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        return [
            ("AutoStop: 9 minutes of quiet keeps recording", !shouldStopForSilence(lastSpeech: t0, now: t0.addingTimeInterval(9 * 60))),
            ("AutoStop: 10 minutes of quiet stops", shouldStopForSilence(lastSpeech: t0, now: t0.addingTimeInterval(10 * 60))),
            ("AutoStop: speech resets the clock", !shouldStopForSilence(lastSpeech: t0.addingTimeInterval(9 * 60), now: t0.addingTimeInterval(15 * 60))),
            ("Capture health: warns after 90s with nothing heard", shouldWarnNoCapture(startedAt: t0, lastSpeech: t0, now: t0.addingTimeInterval(90), alreadyWarned: false)),
            ("Capture health: no warning at 60s", !shouldWarnNoCapture(startedAt: t0, lastSpeech: t0, now: t0.addingTimeInterval(60), alreadyWarned: false)),
            ("Capture health: no warning once speech was heard", !shouldWarnNoCapture(startedAt: t0, lastSpeech: t0.addingTimeInterval(5), now: t0.addingTimeInterval(200), alreadyWarned: false)),
            ("Capture health: warns only once", !shouldWarnNoCapture(startedAt: t0, lastSpeech: t0, now: t0.addingTimeInterval(200), alreadyWarned: true)),
        ]
    }
}
