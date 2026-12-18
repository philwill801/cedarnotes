import Foundation

/// Only persisted audio-anchored rows are eligible for quote seeking.
enum QuoteAudioClock {
    static func part(seconds: TimeInterval, lengths: [TimeInterval]) -> (index: Int, offset: TimeInterval)? {
        guard seconds.isFinite, seconds >= 0, !lengths.isEmpty, lengths.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        var local = seconds
        for (i,length) in lengths.enumerated() {
            if local < length { return (i,local) }
            local -= length
        }
        return nil
    }

    static func intactSequence(_ names: [String], meetingID: Int64) -> Bool {
        guard !names.isEmpty else { return false }
        let root = "meeting-\(meetingID)"
        return names.enumerated().allSatisfy { i, actual in
            let expected = i == 0 ? root + ".wav" : root + "-partphone-" + String(format: "%08d", i) + ".wav"
            return actual == expected
        }
    }
}
