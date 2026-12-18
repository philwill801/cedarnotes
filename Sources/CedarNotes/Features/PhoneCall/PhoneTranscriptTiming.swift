import Foundation

extension PhoneTranscriptRow {
    /// Map recognized text onto concatenated audio. Keep text with a usable
    /// start even when the recognizer's end cannot support a quote or label.
    static func recognized(text: String, start: TimeInterval, end: TimeInterval?,
                           partDuration: TimeInterval, partOffset: TimeInterval,
                           speakerPolicy: PhoneSpeakerPolicy) -> Self? {
        let seconds = partOffset + start
        guard partDuration.isFinite, partDuration > 0, partOffset.isFinite, partOffset >= 0,
              start.isFinite, start >= 0, start < partDuration, seconds.isFinite else { return nil }
        // Allow a small recognizer rounding overrun but never label or anchor
        // against a range that lies outside the authenticated part.
        if let end, end.isFinite, end > start, end <= partDuration + 0.1 {
            let clipped = partOffset + min(end, partDuration)
            if clipped.isFinite && clipped > seconds {
                return .init(text: text, seconds: seconds, speaker: speakerPolicy.label(start: seconds, end: clipped), hasReliableAudioTime: true)
            }
        }
        return .init(text: text, seconds: seconds, speaker: PhoneSpeakerPolicy.unassigned, hasReliableAudioTime: false)
    }
}
