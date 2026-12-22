import Foundation

/// Read-only prototype: match *existing* remote rows to uniquely matching text
/// from an offline pass over the same authenticated system-audio stream. Only
/// the offline pass supplies timestamps on that stream's clock. Never infer
/// identity from a live callback timestamp, which may be an arrival time.
enum AnonymousAnchorPolicy {
    struct LiveRow {
        let id: Int64
        let text: String
        let isUnlabeledRemote: Bool
    }
    struct OfflineRow {
        let text: String
        let start: TimeInterval
        let end: TimeInterval?
    }

    /// Diagnostics/proposals only. A caller would still need to verify the source
    /// track, row's current label, and original text before committing an update.
    static func proposals(live: [LiveRow], offline: [OfflineRow], duration: TimeInterval,
                          attribution: PhoneSpeakerPolicy) -> [Int64: String] {
        guard duration.isFinite, duration > 0 else { return [:] }
        var liveOccurrences: [String: Int] = [:]
        var liveIDs: [Int64: Int] = [:]
        var offlineOccurrences: [String: [OfflineRow]] = [:]
        for row in live {
            liveIDs[row.id, default: 0] += 1
            if let text = anchor(row.text) { liveOccurrences[text, default: 0] += 1 }
        }
        for row in offline {
            if let text = anchor(row.text) { offlineOccurrences[text, default: []].append(row) }
        }
        var labels: [Int64: String] = [:]
        for row in live where row.isUnlabeledRemote && row.id > 0 && liveIDs[row.id] == 1 {
            guard let text = anchor(row.text), liveOccurrences[text] == 1,
                  let matches = offlineOccurrences[text], matches.count == 1,
                  let match = matches.first, let end = match.end, match.start.isFinite,
                  end.isFinite, match.start >= 0, end <= duration, end > match.start else { continue }
            let result = attribution.label(start: match.start, end: end)
            if result != PhoneSpeakerPolicy.unassigned { labels[row.id] = result }
        }
        return labels
    }

    private static func anchor(_ text: String) -> String? {
        let tokens = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        guard tokens.count >= 4, tokens.reduce(0, { $0 + $1.count }) >= 18 else { return nil }
        return tokens.joined(separator: " ")
    }

    static func tests() -> [(String, Bool)] {
        let a = "We matched the first sample."
        let b = "The second speaker chose Thursday."
        let c = "This remark crosses two speakers."
        let d = "Please send the revised proposal."
        let e = "Someone already named this speaker."
        let z = "A duplicate row id cannot anchor."
        let policy = PhoneSpeakerPolicy(windows: [.init(start: 0, end: 4, speaker: 9), .init(start: 4, end: 9, speaker: 3)])
        func live(_ id: Int64, _ text: String, remote: Bool = true) -> LiveRow { .init(id: id, text: text, isUnlabeledRemote: remote) }
        func offline(_ text: String, _ start: TimeInterval, _ end: TimeInterval?) -> OfflineRow { .init(text: text, start: start, end: end) }
        let result = proposals(live: [live(1,a),live(2,b),live(3,c),live(4,d),live(5,e,remote: false),live(6,z),live(8,"That works")],
                               offline: [offline("WE MATCHED THE FIRST SAMPLE",1,2),offline(b,5,6),offline(c,3.5,4.6),offline(d,1,2),offline(d,6,7),offline(e,1,2),offline(z,1,nil),offline("That works",5,6)],
                               duration: 9, attribution: policy)
        let duplicateID = proposals(live: [live(1,a),live(1,b)], offline: [offline(a,1,2),offline(b,5,6)], duration: 9, attribution: policy)
        let duplicateText = proposals(live: [live(1,a),live(2,a,remote: false)], offline: [offline(a,1,2)], duration: 9, attribution: policy)
        let outside = proposals(live: [live(1,a)], offline: [offline(a,8,10)], duration: 9, attribution: policy)
        return [
            ("case and punctuation normalize, and a unique trusted anchor gets an anonymous label", result[1] == "Speaker 1"),
            ("a different speaker gets a distinct label on the same audio clock", result[2] == "Speaker 2"),
            ("overlapping speakers never receive an inferred label", result[3] == nil),
            ("a phrase repeated in the offline transcript never receives a label", result[4] == nil),
            ("a previously labeled or local row is untouched", result[5] == nil),
            ("a missing end timestamp cannot justify an attribution", result[6] == nil),
            ("short phrases cannot anchor", result[8] == nil),
            ("duplicate row IDs cannot anchor", duplicateID.isEmpty),
            ("identical phrase elsewhere in the live transcript blocks ambiguous anchor", duplicateText.isEmpty),
            ("invalid or out-of-track audio spans cannot anchor", outside.isEmpty),
        ]
    }
}
