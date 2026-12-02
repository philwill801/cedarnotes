import Foundation

/// Builds the transcript text handed to the on-device Ask engine: timestamped,
/// speaker-labeled lines, windowed to fit the model's context. Pure Foundation so
/// the AskTests target can compile it standalone.
enum AskTranscript {
    struct Entry {
        let channel: String
        let t: TimeInterval?
        let text: String
    }

    static func stamp(_ t: TimeInterval?) -> String {
        guard let t else { return "[--:--]" }
        let s = max(0, Int(t.rounded(.down)))
        return String(format: "[%d:%02d]", s / 60, s % 60)
    }

    /// Head + tail windowing: mid-call questions are usually about recent talk,
    /// but decisions land early too - keep both ends and mark the omission.
    static func build(entries: [Entry], cap: Int = 14000) -> String {
        let lines = entries
            .map { (entry: $0, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.text.isEmpty }
            .map { "\(stamp($0.entry.t)) \($0.entry.channel): \($0.text)" }
        let full = lines.joined(separator: "\n")
        guard full.count > cap, cap > 2200 else { return full }
        let headCap = 2000
        let head = String(full.prefix(headCap))
        let tail = String(full.suffix(cap - headCap - 60))
        return head + "\n[... middle of transcript omitted for length ...]\n" + tail
    }
}
