import Foundation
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
    static let promptInstructions = """
    You summarize work calls. Given a transcript with speaker labels, produce exactly:
    SUMMARY
    3-5 bullet points covering what was discussed.
    DECISIONS
    Bullet points of decisions made, or "None."
    ACTION ITEMS
    Bullet points as "- [owner] task", owner being a speaker name when clear, or "None."
    Keep it tight. No preamble.
    """

    static func summarize(transcript: String) async -> SummaryOutcome {
        let trimmed = String(transcript.prefix(14000))
        guard !trimmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .unavailable("Nothing was transcribed.")
        }
        if #available(macOS 26, *) {
            if let text = await appleIntelligenceSummary(transcript: trimmed) {
                return .text(text)
            }
        }
        if let text = await ollamaSummary(transcript: trimmed) {
            return .text(text)
        }
        return .unavailable("No local model found. Install Ollama (https://ollama.com) and run `ollama pull llama3.1:8b`, or update to macOS 26 with Apple Intelligence, then click Summarize again.")
    }

    // MARK: - Apple Intelligence

    private static func appleIntelligenceSummary(transcript: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            do {
                let session = LanguageModelSession(instructions: "You summarize work calls. Given a transcript with speaker labels, produce exactly:\nSUMMARY\n3-5 bullet points covering what was discussed.\nDECISIONS\nBullet points of decisions made, or None.\nACTION ITEMS\nBullet points as - [owner] task, owner being a speaker name when clear, or None.\nKeep it tight. No preamble.")
                let response = try await session.respond(to: "Transcript:\n\n\(transcript)")
                let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            } catch {
                NSLog("CedarNotes: Apple Intelligence summary failed: \(error.localizedDescription)")
                return nil
            }
        }
        #endif
        return nil
    }

    // MARK: - Ollama

    private static let ollamaBase = URL(string: "http://127.0.0.1:11434")!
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

    private static func pickOllamaModel() async -> String? {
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
