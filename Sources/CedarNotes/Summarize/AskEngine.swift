import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

enum AskOutcome {
    case text(String, engine: String)
    case unavailable(String)
}

/// Mid-call questions about the transcript so far, on-device only (Phil's rule:
/// no paid services, nothing leaves the Mac). Same two engines as Summarizer:
/// 1) Apple Intelligence (built into macOS 26+)
/// 2) Ollama (free local models at 127.0.0.1:11434)
final class AskEngine {
    static let instructions = """
    You answer questions about a meeting transcript with speaker labels. \
    "You" is the app owner; "Others" is everyone else on the call. \
    Answer only from the transcript - if it does not contain the answer, say that in one sentence. \
    Be brief: a sentence or a short list. No preamble.
    """

    static func answer(question: String, transcript: String) async -> AskOutcome {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return .unavailable("Type a question first.") }
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .unavailable("Nothing has been transcribed yet.")
        }
        if #available(macOS 26, *) {
            if let text = await appleIntelligenceAnswer(question: q, transcript: transcript) {
                return .text(text, engine: "Apple Intelligence")
            }
        }
        if let text = await ollamaAnswer(question: q, transcript: transcript) {
            return .text(text, engine: "Ollama (local)")
        }
        return .unavailable("No local model found. CedarNotes answers on-device using Apple Intelligence (macOS 26 or later) or Ollama; turn on Apple Intelligence or install Ollama, then ask again.")
    }

    // MARK: - Apple Intelligence

    private static func appleIntelligenceAnswer(question: String, transcript: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            do {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: "Transcript so far:\n\n\(transcript)\n\nQuestion: \(question)")
                let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            } catch {
                NSLog("CedarNotes: Apple Intelligence answer failed: \(error.localizedDescription)")
                return nil
            }
        }
        #endif
        return nil
    }

    // MARK: - Ollama

    private static func ollamaAnswer(question: String, transcript: String) async -> String? {
        guard let model = await Summarizer.pickOllamaModel() else { return nil }
        var request = URLRequest(url: Summarizer.ollamaBase.appendingPathComponent("api/generate"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 600  // cold local models can take minutes to load
        let body: [String: Any] = [
            "model": model,
            "stream": false,
            "system": instructions,
            "prompt": "Transcript so far:\n\n\(transcript)\n\nQuestion: \(question)",
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = json["response"] as? String else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        } catch {
            NSLog("CedarNotes: Ollama answer failed: \(error.localizedDescription)")
            return nil
        }
    }
}
