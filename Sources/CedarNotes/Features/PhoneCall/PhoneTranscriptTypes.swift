import Foundation

struct PhoneTranscriptRow {
    let text: String
    let seconds: TimeInterval
    let speaker: String
    let hasReliableAudioTime: Bool
}

enum RecordedAudioSource {
    static let speakerphone = "Speakerphone"
    static let imported = "Imported audio"
    static func supportsQuotePlayback(_ source: String) -> Bool { source == speakerphone || source == imported }
}
