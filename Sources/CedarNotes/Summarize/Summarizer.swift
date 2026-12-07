import Foundation
import NaturalLanguage
#if canImport(FoundationModels)
import FoundationModels
#endif

enum SummaryOutcome {
    case text(String)
    case unavailable(String)
}

/// Meeting summaries with zero paid services:
/// 1) Apple Intelligence (built into macOS 26+, no install)
/// 2) Ollama (free local models at 127.0.0.1:11434)
final class Summarizer {
    /// Steering supplied by feature areas (template structure, the user's typed notes,
    /// profile context) for one call. Set by `summarize(transcript:meetingId:)`.
    struct Guidance { var structure: String? = nil; var extra: String = "" }
    nonisolated(unsafe) static var guidanceHook: ((Int64?) -> Guidance)?
    nonisolated(unsafe) static var activeGuidance = Guidance()

    static var promptInstructions: String {
        var base = defaultInstructions
        if let st = activeGuidance.structure, !st.isEmpty { base = st }
        if !activeGuidance.extra.isEmpty { base += "\n\n" + activeGuidance.extra }
        return base
    }

    static let defaultInstructions = """
    You summarize work calls. Given a transcript with speaker labels, produce exactly:
    SUMMARY
    3-5 bullet points covering what was discussed.
    DECISIONS
    Bullet points of decisions made, or "None."
    ACTION ITEMS
    Bullet points as "- [owner] task", owner being a speaker name when clear, or "None."
    Keep it tight. No preamble.
    """

    /// First line of a summary written by the built-in fallback (no language model
    /// was available). Such a summary is replaced automatically once a model works.
    static let basicMarker = "BASIC SUMMARY"
    static func isBasic(_ summary: String) -> Bool { summary.hasPrefix(basicMarker) }

    /// Which engine wrote the most recent summary ("Apple Intelligence", "Ollama", "basic").
    nonisolated(unsafe) static var lastEngine = ""
    /// Why Apple Intelligence did not answer on the most recent attempt.
    nonisolated(unsafe) static var lastAppleProblem = ""

    static func summarize(transcript: String, meetingId: Int64?) async -> SummaryOutcome {
        activeGuidance = guidanceHook?(meetingId) ?? Guidance()
        defer { activeGuidance = Guidance() }
        return await summarize(transcript: transcript)
    }

    static func summarize(transcript: String) async -> SummaryOutcome {
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .unavailable("Nothing was transcribed.")
        }
        lastAppleProblem = ""
        if #available(macOS 26, *) {
            if let text = await appleIntelligenceSummary(transcript: transcript) {
                lastEngine = "Apple Intelligence"
                return .text(text)
            }
        } else {
            lastAppleProblem = "this Mac is older than macOS 26"
        }
        if let text = await ollamaSummary(transcript: String(transcript.prefix(14000))) {
            lastEngine = "Ollama"
            return .text(text)
        }
        // No language model answered. Write a plain extractive summary instead of
        // leaving the call without one; it is upgraded automatically later.
        lastEngine = "basic"
        return .text(basicSummary(transcript: transcript, reason: lastAppleProblem))
    }

    /// Plain-language reason Apple Intelligence can't be used right now, or nil if it is available.
    static func appleAvailabilityProblem() -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return nil
            case .unavailable(let reason):
                let d = String(describing: reason).lowercased()
                if d.contains("notenabled") { return "Apple Intelligence is turned off. Turn it on in System Settings > Apple Intelligence & Siri." }
                if d.contains("noteligible") { return "this Mac doesn't support Apple Intelligence." }
                if d.contains("notready") { return "the Apple Intelligence model is still downloading. Try again in a while." }
                return "Apple Intelligence is unavailable (\(d))."
            @unknown default:
                return "Apple Intelligence is unavailable."
            }
        }
        #endif
        return "this Mac is older than macOS 26."
    }

    /// Splits transcript lines into chunks of at most `maxChars` (a long single line is cut).
    static func chunks(of text: String, maxChars: Int) -> [String] {
        var out: [String] = []
        var cur = ""
        for lineSub in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = String(lineSub)
            while line.count > maxChars {
                if !cur.isEmpty { out.append(cur); cur = "" }
                out.append(String(line.prefix(maxChars)))
                line = String(line.dropFirst(maxChars))
            }
            if cur.count + line.count + 1 > maxChars, !cur.isEmpty {
                out.append(cur)
                cur = ""
            }
            cur += (cur.isEmpty ? "" : "\n") + line
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    // MARK: - Built-in fallback (no model)

    private static let stop: Set<String> = ["the","a","an","and","or","but","so","to","of","in","on","at","for","with","is","are","was","were","be","been","it","its","that","this","these","those","i","you","we","they","he","she","them","us","my","our","your","their","um","uh","yeah","okay","ok","like","just","you know","really","very","have","has","had","do","does","did","not","no","yes","there","here","what","when","where","who","how","if","then","than","as","from","by","about","into","out","up","down","over","can","could","would","should","will","going","gonna","get","got","one","thing","things","kind","sort","some","any","all","more","also"]

    static func basicSummary(transcript: String, reason: String) -> String {
        struct Sent { let speaker: String; let text: String; let order: Int }
        var sents: [Sent] = []
        var order = 0
        for lineSub in transcript.split(separator: "\n") {
            var line = String(lineSub)
            if line.hasPrefix("["), let close = line.firstIndex(of: "]") {
                line = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            }
            var speaker = ""
            if let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) <= 30 {
                speaker = String(line[..<colon])
                line = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
            let tok = NLTokenizer(unit: .sentence)
            tok.string = line
            tok.enumerateTokens(in: line.startIndex..<line.endIndex) { r, _ in
                let t = String(line[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { sents.append(Sent(speaker: speaker, text: t, order: order)); order += 1 }
                return true
            }
        }
        func words(_ t: String) -> [String] {
            let tok = NLTokenizer(unit: .word)
            tok.string = t
            var w: [String] = []
            tok.enumerateTokens(in: t.startIndex..<t.endIndex) { r, _ in w.append(String(t[r]).lowercased()); return true }
            return w
        }
        var freq: [String: Int] = [:]
        for s in sents { for w in words(s.text) where w.count > 2 && !stop.contains(w) { freq[w, default: 0] += 1 } }
        func clean(_ t: String) -> String {
            var x = t
            for filler in ["Um, ", "um, ", "Uh, ", "uh, ", "Um ", "um ", "Uh ", "uh ", "You know, ", "you know, "] {
                x = x.replacingOccurrences(of: filler, with: "")
            }
            return x.trimmingCharacters(in: .whitespaces)
        }
        let scored: [(Sent, Double)] = sents.compactMap { s in
            let w = words(s.text)
            guard w.count >= 7 else { return nil }
            let sum = w.filter { !stop.contains($0) }.reduce(0) { $0 + (freq[$1] ?? 0) }
            let digits = s.text.contains(where: \.isNumber) ? 1.15 : 1.0
            return (s, Double(sum) / Double(w.count).squareRoot() * digits)
        }
        let top = scored.sorted { $0.1 > $1.1 }.prefix(6).map { $0.0 }.sorted { $0.order < $1.order }
        func matches(_ pattern: String, _ t: String) -> Bool {
            t.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        let decisionPat = "\\b(decided|decision|agreed|we('| wi)ll go with|approved|signed|under contract|settled on)\\b"
        let actionPat = "\\b(i('| wi)ll|we('| wi)ll|need to|going to|follow up|next step|will send|will update|by (monday|tuesday|wednesday|thursday|friday|tomorrow|next week))\\b"
        let decisions = sents.filter { matches(decisionPat, $0.text) }.prefix(4)
        let actions = sents.filter { matches(actionPat, $0.text) && $0.text.count > 25 }.prefix(6)
        func bullet(_ s: Sent, owner: Bool) -> String {
            let who = (owner && !s.speaker.isEmpty) ? "[\(s.speaker)] " : ""
            return "- \(who)\(clean(s.text))"
        }
        var out = "\(basicMarker) (written by CedarNotes without an AI model\(reason.isEmpty ? "" : ": \(reason)")) Fix that and press Summarize again for a full summary.\n\nSUMMARY\n"
        out += top.isEmpty ? "- Not enough speech to summarize.\n" : top.map { bullet($0, owner: false) }.joined(separator: "\n") + "\n"
        out += "\nDECISIONS\n" + (decisions.isEmpty ? "None." : decisions.map { bullet($0, owner: false) }.joined(separator: "\n")) + "\n"
        out += "\nACTION ITEMS\n" + (actions.isEmpty ? "None." : actions.map { bullet($0, owner: true) }.joined(separator: "\n"))
        return out
    }

    // MARK: - Apple Intelligence

    private static func appleIntelligenceSummary(transcript: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            if let problem = appleAvailabilityProblem() {
                lastAppleProblem = problem
                return nil
            }
            do {
                // The on-device model has a small context window, so long calls are
                // summarized in parts and the parts are then combined.
                var notes = chunks(of: transcript, maxChars: 4500)
                var rounds = 0
                while notes.count > 1 && rounds < 4 {
                    var partials: [String] = []
                    for part in notes {
                        let session = LanguageModelSession(instructions: "You take notes on one part of a work call transcript. Write 4 to 6 terse bullets: topics, decisions, and action items with the owner's name. No preamble.")
                        let r = try await session.respond(to: "Transcript part:\n\n\(part)")
                        partials.append(r.content.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    let joined = partials.joined(separator: "\n")
                    notes = joined.count > 4500 ? chunks(of: joined, maxChars: 4500) : [joined]
                    rounds += 1
                    if notes.count == 1 { return try await finalAppleSummary(notes: notes[0], isNotes: true) }
                }
                return try await finalAppleSummary(notes: notes.first ?? "", isNotes: rounds > 0)
            } catch {
                lastAppleProblem = "the Apple Intelligence model returned an error (\(error.localizedDescription))."
                NSLog("CedarNotes: Apple Intelligence summary failed: \(error.localizedDescription)")
                return nil
            }
        }
        #endif
        return nil
    }

    #if canImport(FoundationModels)
    @available(macOS 26, *)
    private static func finalAppleSummary(notes: String, isNotes: Bool) async throws -> String? {
        let session = LanguageModelSession(instructions: promptInstructions)
        let lead = isNotes ? "Notes from each part of the call, in order:\n\n" : "Transcript:\n\n"
        let response = try await session.respond(to: lead + notes)
        let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
    #endif

    // MARK: - Ollama

    static let ollamaBase = URL(string: "http://127.0.0.1:11434")!
    private static let preferredModels = ["llama3.1:8b", "llama3.1", "llama3.2", "qwen2.5", "mistral", "gemma2"]

    private static func ollamaSummary(transcript: String) async -> String? {
        guard let model = await pickOllamaModel() else { return nil }
        var request = URLRequest(url: ollamaBase.appendingPathComponent("api/generate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 600  // first request on a cold model can load several GB into memory; be forgiving
        let body: [String: Any] = [
            "model": model,
            "stream": false,
            "system": promptInstructions,
            "prompt": "Transcript:\n\n" + transcript,
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = json["response"] as? String else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        } catch {
            NSLog("CedarNotes: Ollama summary failed: \(error.localizedDescription)")
            return nil
        }
    }

    static func pickOllamaModel() async -> String? {
        let override = UserDefaults.standard.string(forKey: "ollamaModel")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let override, !override.isEmpty { return override }
        do {
            let (data, response) = try await URLSession.shared.data(from: ollamaBase.appendingPathComponent("api/tags"))
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]] else { return nil }
            let names = models.compactMap { $0["name"] as? String }
            for wanted in preferredModels {
                if let match = names.first(where: { $0.hasPrefix(wanted) }) { return match }
            }
            return names.first
        } catch {
            return nil
        }
    }
}
