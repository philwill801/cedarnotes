import Foundation

/// Conservative per-call attribution for mono speakerphone audio. This assigns
/// transcript text to clear portions of the model's windows; it does not isolate
/// overlapping voices or identify a person. Do not use across separate files.
struct PhoneSpeakerPolicy {
    static let unassigned = "Speaker uncertain"
    static let nearbySpeakerGuard: TimeInterval = 0.18
    struct Window: Decodable, Sendable {
        let start: TimeInterval
        let end: TimeInterval
        let speaker: Int
    }

    struct Uncertain: Decodable, Sendable {
        let start: TimeInterval
        let end: TimeInterval
    }
    struct ModelOutput: Decodable, Sendable {
        let windows: [Window]
        let uncertain: [Uncertain]
    }
    private let uncertain: [Uncertain]
    private let windows: [Window]
    private let names: [Int: String]
    private let otherSpeakerGuard: TimeInterval

    init(windows: [Window], uncertain: [Uncertain] = [], otherSpeakerGuard: TimeInterval = Self.nearbySpeakerGuard) {
        let valid = windows.filter { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start && $0.speaker >= 0 }
            .sorted { ($0.start, $0.end, $0.speaker) < ($1.start, $1.end, $1.speaker) }
        self.windows = valid
        self.uncertain = uncertain.filter { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end > $0.start }
        var result: [Int: String] = [:]
        for w in valid where result[w.speaker] == nil { result[w.speaker] = "Speaker \(result.count + 1)" }
        names = result
        self.otherSpeakerGuard = max(0, otherSpeakerGuard)
    }

    func label(start: TimeInterval, end: TimeInterval) -> String {
        guard start.isFinite, end.isFinite, start >= 0, end - start >= 0.08 else { return Self.unassigned }
        if uncertain.contains(where: { min(end, $0.end) - max(start, $0.start) > 0.04 }) { return Self.unassigned }
        var speaker: Int?
        var intervals: [(TimeInterval, TimeInterval)] = []
        let tolerance: TimeInterval = 0.025
        for w in windows {
            if w.start >= end { break }
            let a = max(start, w.start), b = min(end, w.end)
            guard b - a > tolerance else { continue }
            if let speaker, speaker != w.speaker { return Self.unassigned }
            speaker = w.speaker
            intervals.append((a, b))
        }
        guard let speaker, let name = names[speaker] else { return Self.unassigned }
        if otherSpeakerGuard > 0 {
            let a = max(0, start - otherSpeakerGuard), b = end + otherSpeakerGuard
            for w in windows {
                if w.start >= b { break }
                if w.speaker != speaker && min(b, w.end) - max(a, w.start) > tolerance { return Self.unassigned }
            }
        }
        var covered: TimeInterval = 0
        var last = start
        for (a, b) in intervals {
            covered += max(0, b - max(a, last))
            last = max(last, b)
        }
        return covered >= (end - start) * 0.8 ? name : Self.unassigned
    }
}
