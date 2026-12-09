import Foundation

/// Answers chat questions over retrieved meeting passages. On-device only, same
/// engines as AskEngine (Apple Intelligence, then Ollama); when no model works,
/// falls back to quoting the best transcript lines with their timestamps.
enum ChatEngine {
    struct Answer {
        let text: String
        let engine: String?
        let citations: [ChatCitation]
    }

    static func answer(question: String, scope: ChatScope) async -> Answer {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Answer(text: "Type a question first.", engine: nil, citations: []) }
        let ranked = ChatRetrieval.rank(query: q, passages: ChatRetrieval.load(scope: scope))
        guard !ranked.isEmpty else {
            return Answer(text: "Nothing in your meetings mentions that yet.", engine: nil, citations: [])
        }
        let context = contextString(ranked: ranked)
        if case .text(let text, let engine) = await AskEngine.answer(question: q, transcript: context) {
            return Answer(text: text, engine: engine, citations: citations(from: ranked))
        }
        if let fb = fallbackAnswer(ranked: ranked) {
            return Answer(text: fb, engine: nil, citations: citations(from: ranked))
        }
        return Answer(text: "Nothing in your meetings mentions that yet.", engine: nil, citations: [])
    }

    /// The retrieved passages as labeled context, each with its meeting and timestamp.
    static func contextString(ranked: [(ChatRetrieval.Passage, Double)]) -> String {
        ranked.map { (p, _) in
            let when = p.t.map { ", " + Database.formatClock($0) } ?? ""
            let kind = p.kind == .transcript ? "transcript" : (p.kind == .summary ? "summary" : "private notes")
            return "[\(p.meetingTitle), \(dateLabel(p.startedAt))\(when), \(kind)]\n\(p.text)"
        }.joined(separator: "\n\n")
    }

    /// Deterministic answer when no local model is available: quote the best lines.
    static func fallbackAnswer(ranked: [(ChatRetrieval.Passage, Double)], limit: Int = 3) -> String? {
        let top = ranked.prefix(limit)
        guard !top.isEmpty else { return nil }
        var lines = ["No local model answered, so here are the closest lines from your meetings:"]
        for (p, _) in top {
            let when = p.t.map { Database.formatClock($0) + " " } ?? ""
            lines.append("- \(p.meetingTitle) (\(dateLabel(p.startedAt))), \(when)\"\(firstLine(p.text))\"")
        }
        return lines.joined(separator: "\n")
    }

    /// Where an answer came from: unique meeting/timestamp pairs, best first.
    static func citations(from ranked: [(ChatRetrieval.Passage, Double)]) -> [ChatCitation] {
        var seen = Set<String>()
        var out: [ChatCitation] = []
        for (p, _) in ranked {
            let key = "\(p.meetingId)-\(p.t.map { String(Int($0)) } ?? "x")-\(p.kind.rawValue)"
            guard seen.insert(key).inserted else { continue }
            out.append(ChatCitation(id: key, meetingId: p.meetingId, title: p.meetingTitle, t: p.t, quote: firstLine(p.text), date: p.startedAt))
            if out.count >= 4 { break }
        }
        return out
    }

    static func dateLabel(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MMM d, yyyy"
        return f.string(from: d)
    }

    static func firstLine(_ s: String) -> String {
        let line = s.split(separator: "\n").first.map(String.init) ?? s
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 120 ? String(trimmed.prefix(120)) + "…" : trimmed
    }

    // MARK: - Rewrite a summary with Undo

    /// Non-model core of a rewrite: back up the current summary, then store the new text.
    @discardableResult
    static func applyRewrite(meetingId: Int64, newText: String) -> Bool {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let m = Database.shared.meetings().first(where: { $0.id == meetingId }),
              !m.summary.isEmpty, !trimmed.isEmpty else { return false }
        ChatStore.pushSummaryBackup(meetingId: meetingId, m.summary)
        Database.shared.setSummary(meetingId: meetingId, summary: trimmed)
        return true
    }

    /// Restore the most recent backed-up summary. False when there is nothing to undo.
    @discardableResult
    static func undoSummaryRewrite(meetingId: Int64) -> Bool {
        guard let prev = ChatStore.popSummaryBackup(meetingId: meetingId) else { return false }
        Database.shared.setSummary(meetingId: meetingId, summary: prev)
        return true
    }

    static func canUndo(meetingId: Int64) -> Bool { !ChatStore.backups(meetingId).isEmpty }

    /// Rewrite a meeting's summary with an on-device model, keeping the original under Undo.
    static func rewriteWithModel(meetingId: Int64, instruction: String) async -> Bool {
        let instr = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instr.isEmpty,
              let m = Database.shared.meetings().first(where: { $0.id == meetingId }),
              !m.summary.isEmpty else { return false }
        let prompt = "Rewrite the meeting notes below following this instruction: \(instr)\nOutput only the rewritten notes, nothing else."
        guard case .text(let text, _) = await AskEngine.answer(question: prompt, transcript: m.summary) else { return false }
        return applyRewrite(meetingId: meetingId, newText: text)
    }
}
