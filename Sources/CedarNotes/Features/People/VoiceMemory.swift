import Foundation

// Speaker voice memory. When a call is split into "Speaker N", the helper also writes one
// voice embedding per speaker. Naming a speaker saves that voice under the name (averaged
// over calls). On later calls, speakers whose voice matches a saved name are labeled
// automatically. All on this Mac. Needs the speaker-detection setup (diarization models).

enum VoiceMemory {
    static let area = "voice"
    static let threshold = 0.62   // cosine similarity needed to auto-label
    static let margin = 0.05      // best match must beat the runner-up by this much

    struct Print: Codable, Equatable { var v: [Double]; var n: Int }

    static func cosine(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var d = 0.0, x = 0.0, y = 0.0
        for i in 0..<a.count { d += a[i] * b[i]; x += a[i] * a[i]; y += b[i] * b[i] }
        return x > 0 && y > 0 ? d / (x.squareRoot() * y.squareRoot()) : 0
    }

    static func average(_ p: Print, adding v: [Double]) -> Print {
        guard p.v.count == v.count else { return Print(v: v, n: 1) }
        let n = Double(p.n)
        return Print(v: zip(p.v, v).map { ($0 * n + $1) / (n + 1) }, n: p.n + 1)
    }

    /// Assigns each label to at most one known name; returns label -> name.
    static func match(pending: [String: [Double]], known: [String: Print]) -> [String: String] {
        var pairs: [(label: String, name: String, score: Double, second: Double)] = []
        for (label, v) in pending {
            let scored = known.map { ($0.key, cosine(v, $0.value.v)) }.sorted { $0.1 > $1.1 }
            guard let best = scored.first, best.1 >= threshold else { continue }
            let second = scored.dropFirst().first?.1 ?? 0
            if best.1 - second >= margin { pairs.append((label, best.0, best.1, second)) }
        }
        var out: [String: String] = [:], used = Set<String>()
        for p in pairs.sorted(by: { $0.score > $1.score }) where !used.contains(p.name) && out[p.label] == nil {
            out[p.label] = p.name; used.insert(p.name)
        }
        return out
    }

    static func known() -> [String: Print] {
        guard let s = FeatureKV.get(area, "names"), let d = s.data(using: .utf8),
              let k = try? JSONDecoder().decode([String: Print].self, from: d) else { return [:] }
        return k
    }
    static func saveKnown(_ k: [String: Print]) {
        if let d = try? JSONEncoder().encode(k), let s = String(data: d, encoding: .utf8) { FeatureKV.set(area, "names", s) }
    }
    static func pending(meetingId: Int64) -> [String: [Double]] {
        guard let s = FeatureKV.get(area, "pending.\(meetingId)"), let d = s.data(using: .utf8),
              let k = try? JSONDecoder().decode([String: [Double]].self, from: d) else { return [:] }
        return k
    }

    /// Reads helper output (speaker number -> embedding), stores it, auto-labels known voices.
    static func afterSplit(meetingId: Int64, voiceprintsURL: URL) {
        guard let data = try? Data(contentsOf: voiceprintsURL),
              let raw = try? JSONDecoder().decode([String: [Double]].self, from: data), !raw.isEmpty else { return }
        var pend: [String: [Double]] = [:]
        for (k, v) in raw { pend["Speaker \(k)"] = v }
        if let d = try? JSONEncoder().encode(pend), let s = String(data: d, encoding: .utf8) { FeatureKV.set(area, "pending.\(meetingId)", s) }
        for (label, name) in match(pending: pend, known: known()) {
            Database.shared.relabelSegments(meetingId: meetingId, from: label, to: name)
        }
    }

    /// Called when the user names a speaker: save that voice under the name.
    static func enroll(meetingId: Int64, label: String, name: String) {
        guard let v = pending(meetingId: meetingId)[label] else { return }
        var k = known()
        k[name] = k[name].map { average($0, adding: v) } ?? Print(v: v, n: 1)
        saveKnown(k)
    }

    static func forget(name: String) { var k = known(); k.removeValue(forKey: name); saveKnown(k) }

    static func tests() -> [(String, Bool)] {
        let a = [1.0, 0.0, 0.0], b = [0.9, 0.1, 0.0], c = [0.0, 1.0, 0.0], d = [0.0, 0.0, 1.0]
        let kn: [String: Print] = ["Dana": Print(v: a, n: 1), "Marcus": Print(v: c, n: 1)]
        let m = match(pending: ["Speaker 1": b, "Speaker 2": [0.0, 0.95, 0.1], "Speaker 3": d], known: kn)
        let both = match(pending: ["Speaker 1": a, "Speaker 2": b], known: ["Dana": Print(v: a, n: 1)])
        let avg = average(Print(v: [1, 0], n: 1), adding: [0, 1])
        return [
            ("Voice: cosine of equal and orthogonal vectors", abs(cosine(a, a) - 1) < 1e-9 && cosine(a, c) == 0 && cosine([], []) == 0),
            ("Voice: known voices match, unknown voice stays unlabeled", m["Speaker 1"] == "Dana" && m["Speaker 2"] == "Marcus" && m["Speaker 3"] == nil),
            ("Voice: one name goes to only one speaker per call", both.count == 1 && both["Speaker 1"] == "Dana"),
            ("Voice: ambiguous match (two close names) is not labeled", match(pending: ["Speaker 1": a], known: ["X": Print(v: a, n: 1), "Y": Print(v: b, n: 1)]).isEmpty),
            ("Voice: enrolling averages the voice", avg.n == 2 && abs(avg.v[0] - 0.5) < 1e-9),
            ("Voice: save and load round trip", { saveKnown(["T": Print(v: [1, 2], n: 3)]); let r = known()["T"]; forget(name: "T"); return r == Print(v: [1, 2], n: 3) && known()["T"] == nil }()),
        ]
    }
}
