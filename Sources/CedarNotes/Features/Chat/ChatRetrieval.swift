import Foundation

/// Finds the passages of meetings a chat question should be answered from:
/// transcript chunks, summaries and your private notes, ranked BM25-style.
enum ChatRetrieval {
    struct Passage: Hashable {
        enum Kind: String, Hashable { case transcript, summary, notes }
        let meetingId: Int64
        let meetingTitle: String
        let startedAt: Date
        let kind: Kind
        let t: TimeInterval? // timestamp of the first line (transcript passages)
        let channel: String
        let text: String
    }

    static func tokenize(_ s: String) -> [String] {
        s.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init).filter { $0.count >= 2 }
    }

    /// Passages for a scope from the live database (and your Notes-area private notes).
    static func load(scope: ChatScope) -> [Passage] {
        let meetings = Database.shared.meetings()
        return passages(scope: scope, meetings: meetings,
                        segmentsFor: { Database.shared.segments(meetingId: $0) },
                        notesFor: { NotesStore.notes(meetingId: $0) })
    }

    /// Pure builder (testable): transcript chunks of about 5 segments, plus summary and notes.
    static func passages(scope: ChatScope, meetings: [Meeting], segmentsFor: (Int64) -> [Segment], notesFor: (Int64) -> String) -> [Passage] {
        let inScope: (Meeting) -> Bool
        switch scope {
        case .all: inScope = { _ in true }
        case .meeting(let id): inScope = { $0.id == id }
        case .meetings(let ids): inScope = { ids.contains($0.id) }
        }
        var out: [Passage] = []
        for m in meetings where inScope(m) {
            var buf: [Segment] = []
            var chars = 0
            for s in segmentsFor(m.id) {
                buf.append(s); chars += s.text.count
                if buf.count >= 5 || chars >= 450 {
                    out.append(chunk(meeting: m, segs: buf))
                    buf = []; chars = 0
                }
            }
            if !buf.isEmpty { out.append(chunk(meeting: m, segs: buf)) }
            if !m.summary.isEmpty {
                out.append(Passage(meetingId: m.id, meetingTitle: m.title, startedAt: m.startedAt, kind: .summary, t: nil, channel: "", text: m.summary))
            }
            let n = notesFor(m.id)
            if !n.isEmpty {
                out.append(Passage(meetingId: m.id, meetingTitle: m.title, startedAt: m.startedAt, kind: .notes, t: nil, channel: "", text: n))
            }
        }
        return out
    }

    private static func chunk(meeting m: Meeting, segs: [Segment]) -> Passage {
        let text = segs.map { "\($0.channel): \($0.text)" }.joined(separator: "\n")
        return Passage(meetingId: m.id, meetingTitle: m.title, startedAt: m.startedAt, kind: .transcript, t: segs.first?.t, channel: segs.first?.channel ?? "", text: text)
    }

    /// BM25-style ranking (k1 = 1.2, b = 0.75). Returns passages with score > 0, best first.
    static func rank(query: String, passages: [Passage], topK: Int = 8) -> [(Passage, Double)] {
        let terms = Array(Set(tokenize(query)))
        guard !terms.isEmpty, !passages.isEmpty else { return [] }
        let docs = passages.map { tokenize($0.text) }
        let n = Double(docs.count)
        let avg = max(1, docs.map { Double($0.count) }.reduce(0, +) / n)
        var df: [String: Int] = [:]
        for d in docs { for t in Set(d) { df[t, default: 0] += 1 } }
        let k1 = 1.2, b = 0.75
        var scored: [(Passage, Double)] = []
        for (i, d) in docs.enumerated() {
            var tf: [String: Int] = [:]
            for t in d { tf[t, default: 0] += 1 }
            var score = 0.0
            for t in terms {
                guard let f = tf[t], f > 0 else { continue }
                let dft: Double = Double(df[t] ?? 0)
                let idf: Double = log(1.0 + (n - dft + 0.5) / (dft + 0.5))
                let ff: Double = Double(f)
                let len: Double = Double(d.count) / avg
                let norm: Double = ff + k1 * (1.0 - b + b * len)
                let part: Double = idf * ff * (k1 + 1.0) / norm
                score += part
            }
            if score > 0 { scored.append((passages[i], score)) }
        }
        return scored.sorted { a, b2 in
            a.1 != b2.1 ? a.1 > b2.1 : (a.0.startedAt > b2.0.startedAt)
        }.prefix(topK).map { $0 }
    }
}
