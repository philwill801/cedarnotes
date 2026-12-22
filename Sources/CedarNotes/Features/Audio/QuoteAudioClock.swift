import Foundation

/// Only persisted audio-anchored rows are eligible for quote seeking.
enum QuoteAudioClock {
    enum PlayFailure: Error, Sendable {
        case outsideRecording, missingParts, unreadablePart

        var message: String {
            switch self {
            case .outsideRecording: return "This quote is outside the saved recording."
            case .missingParts: return "Some recording parts are missing or out of order. No audio was played."
            case .unreadablePart: return "CedarNotes couldn't verify the saved audio. No audio was played."
            }
        }
    }

    struct VerifiedPart<Payload: Sendable>: Sendable {
        let index: Int
        let payload: Payload
        let offset: TimeInterval
    }

    /// Reads and authenticates all named parts, retaining the selected payload from that same pass.
    /// Never open a second, potentially changed copy of the selected part after checking the clock.
    static func verifiedPart<Payload: Sendable>(seconds: TimeInterval, names: [String], meetingID: Int64,
                                                 read: (Int) -> (duration: TimeInterval, payload: Payload)?)
        -> Result<VerifiedPart<Payload>, PlayFailure> {
        guard seconds.isFinite, seconds >= 0 else { return .failure(.outsideRecording) }
        guard intactSequence(names, meetingID: meetingID) else { return .failure(.missingParts) }
        var remaining = seconds
        var selected: VerifiedPart<Payload>?
        for i in names.indices {
            guard let item = read(i), item.duration.isFinite, item.duration > 0 else { return .failure(.unreadablePart) }
            if selected == nil {
                if remaining < item.duration {
                    selected = VerifiedPart(index: i, payload: item.payload, offset: remaining)
                } else {
                    remaining -= item.duration
                }
            }
        }
        guard let selected else { return .failure(.outsideRecording) }
        return .success(selected)
    }

    static func verifiedPartTests() -> [(String, Bool)] {
        let names = ["meeting-7.wav", "meeting-7-partphone-00000001.wav", "meeting-7-partphone-00000002.wav"]
        var reads: [Int] = []
        let atBoundary = verifiedPart(seconds: 3, names: names, meetingID: 7) { i in reads.append(i); return (3, i) }
        let selected = try? atBoundary.get()
        let damaged = verifiedPart(seconds: 1, names: names, meetingID: 7) { i in i == 2 ? nil : (3, i) }
        let missing = verifiedPart(seconds: 1, names: [names[0], names[2]], meetingID: 7) { i in (3, i) }
        let outside = verifiedPart(seconds: 9, names: names, meetingID: 7) { i in (3, i) }
        let invalid = verifiedPart(seconds: .nan, names: names, meetingID: 7) { i in (3, i) }
        let unreadable: Bool = if case .failure(.unreadablePart) = damaged { true } else { false }
        let hasGap: Bool = if case .failure(.missingParts) = missing { true } else { false }
        let tooFar: Bool = if case .failure(.outsideRecording) = outside { true } else { false }
        let invalidTime: Bool = if case .failure(.outsideRecording) = invalid { true } else { false }
        return [
            ("quote boundary chooses the next authenticated part with zero offset", selected?.index == 1 && selected?.offset == 0 && selected?.payload == 1),
            ("quote authenticates all parts and does not read selected bytes twice", reads == [0,1,2]),
            ("later unreadable part blocks quote playback", unreadable),
            ("missing middle part blocks quote playback", hasGap),
            ("a quote at the end or with a nonfinite time fails closed", tooFar && invalidTime),
        ]
    }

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
