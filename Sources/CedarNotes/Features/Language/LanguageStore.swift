import Foundation
import Speech

/// Area "Language": speech language, custom vocabulary, post-transcription
/// replacements, and summary language. Settings live in FeatureKV under "language".
/// Everything here is on-device: Apple's speech assets and Apple's on-device
/// summarizer, no network, no accounts.
enum LanguageStore {
    static let area = "language"

    // MARK: - Speech language

    /// Locales we offer, in display order. The real list shown to the user is this
    /// intersected with what the on-device speech engine supports on this Mac
    /// (see supportedSpeechLocales()).
    static let curatedLocaleIds = [
        "en-US", "en-GB", "en-AU", "en-CA", "en-IN",
        "es-ES", "es-MX", "es-US", "fr-FR", "fr-CA", "de-DE", "it-IT",
        "pt-BR", "pt-PT", "nl-NL", "sv-SE", "da-DK", "nb-NO", "fi-FI",
        "pl-PL", "ja-JP", "ko-KR", "zh-CN", "zh-TW", "hi-IN", "id-ID",
        "vi-VN", "th-TH", "tr-TR", "uk-UA", "ru-RU", "ar-SA",
    ]

    /// Normalize "en_US" and "en-US" to one form for comparison.
    static func normalized(_ identifier: String) -> String {
        identifier.replacingOccurrences(of: "_", with: "-").lowercased()
    }

    /// True when the locale is one the on-device speech engine reports supporting.
    static func isSupported(_ localeId: String, supported: Set<Locale>) -> Bool {
        let want = normalized(localeId)
        return supported.contains { normalized($0.identifier) == want }
    }

    /// Locales the speech engine on this Mac can actually use, filtered from the
    /// curated list by SFSpeechRecognizer.supportedLocales(). Never empty in
    /// practice (English is always supported); falls back to en-US so pickers
    /// always have a selection.
    static func supportedSpeechLocales() -> [Locale] {
        let supported = SFSpeechRecognizer.supportedLocales()
        let ids = curatedLocaleIds.filter { isSupported($0, supported: supported) }
        let chosen = ids.isEmpty ? ["en-US"] : ids
        return chosen.map { Locale(identifier: $0) }
    }

    /// Display name for a locale id, in English ("French (France)").
    static func displayName(_ localeId: String) -> String {
        Locale(identifier: "en-US").localizedString(forIdentifier: localeId) ?? localeId
    }

    /// Speech language for new calls, as a locale id. Default US English.
    static var speechLocaleId: String {
        get { FeatureKV.get(area, "speechLocale") ?? "en-US" }
        set { FeatureKV.set(area, "speechLocale", newValue) }
    }

    /// The locale the transcription engines should use. Referenced by the
    /// integrator's wiring in Transcriber/OfflineTranscriber/AnalyzerTranscriber.
    static var speechLocale: Locale { Locale(identifier: speechLocaleId) }

    // MARK: - Custom vocabulary (names, jargon)

    static let maxContextualStrings = 100

    /// Phrases the user wants recognized correctly ("Jory", "Cedarbench").
    static func vocabulary() -> [String] {
        FeatureKV.getJSON(area, "vocabulary", as: [String].self) ?? []
    }

    static func addVocabulary(_ phrase: String) {
        let clean = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var list = vocabulary()
        guard !list.contains(where: { $0.lowercased() == clean.lowercased() }) else { return }
        list.append(clean)
        FeatureKV.setJSON(area, "vocabulary", list)
    }

    static func removeVocabulary(_ phrase: String) {
        let list = vocabulary().filter { $0 != phrase }
        FeatureKV.setJSON(area, "vocabulary", list)
    }

    /// Bias list handed to the speech engine where it supports one
    /// (SFSpeechRecognitionRequest.contextualStrings, macOS 14+). Capped; the
    /// earliest entries win so the user's first-added names keep priority.
    static func contextualStrings() -> [String] {
        Array(vocabulary().prefix(maxContextualStrings))
    }

    // MARK: - Replacement list (post-transcription fix-ups)

    struct Replacement: Codable, Hashable, Identifiable {
        var id: String
        var from: String
        var to: String
    }

    static func replacements() -> [Replacement] {
        FeatureKV.getJSON(area, "replacements", as: [Replacement].self) ?? []
    }

    @discardableResult
    static func addReplacement(from: String, to: String) -> Replacement? {
        let f = from.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !f.isEmpty, !t.isEmpty, f.lowercased() != t.lowercased() else { return nil }
        var list = replacements()
        if let i = list.firstIndex(where: { $0.from.lowercased() == f.lowercased() }) {
            list[i].to = t
            FeatureKV.setJSON(area, "replacements", list)
            return list[i]
        }
        let rule = Replacement(id: UUID().uuidString, from: f, to: t)
        list.append(rule)
        FeatureKV.setJSON(area, "replacements", list)
        return rule
    }

    static func deleteReplacement(id: String) {
        let list = replacements().filter { $0.id != id }
        FeatureKV.setJSON(area, "replacements", list)
    }

    /// Apply the user's replacement list to a line of transcript text.
    static func applyReplacements(_ text: String) -> String {
        applyRules(replacements().map { (from: $0.from, to: $0.to) }, to: text)
    }

    /// Pure core: whole-phrase, case-insensitive replacement. "granola" ->
    /// "CedarNotes" fixes "we use granola at work" to "we use CedarNotes at work".
    static func applyRules(_ rules: [(from: String, to: String)], to text: String) -> String {
        var result = text
        for rule in rules {
            guard !rule.from.isEmpty, rule.from.lowercased() != rule.to.lowercased() else { continue }
            let pattern = "(?i)\\b" + NSRegularExpression.escapedPattern(for: rule.from) + "\\b"
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            result = re.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: NSRegularExpression.escapedTemplate(for: rule.to)
            )
        }
        return result
    }

    // MARK: - Summary language

    /// Locale id for summaries; empty means "same as the speech language".
    static var summaryLocaleId: String {
        get { FeatureKV.get(area, "summaryLocale") ?? "" }
        set {
            if newValue.isEmpty { FeatureKV.delete(area, "summaryLocale") }
            else { FeatureKV.set(area, "summaryLocale", newValue) }
        }
    }

    /// The locale summaries are written in (falls back to the speech language).
    static var effectiveSummaryLocaleId: String {
        summaryLocaleId.isEmpty ? speechLocaleId : summaryLocaleId
    }

    /// Extra instruction for the summarizer, or "" when English is fine.
    static func summaryLanguageDirective() -> String {
        let id = effectiveSummaryLocaleId
        guard !normalized(id).hasPrefix("en") else { return "" }
        return "Write the entire summary in \(displayName(id)), including the section headings. Keep people's names as they appear in the transcript."
    }

    /// Chain this area's summary-language directive onto whatever guidance other
    /// areas (Notes templates, typed notes, People profile) already supply.
    /// Installed once at launch by LanguageFeature.start().
    static func wrapGuidanceHook() {
        let previous = Summarizer.guidanceHook
        Summarizer.guidanceHook = { meetingId in
            var guidance = previous?(meetingId) ?? Summarizer.Guidance()
            let directive = summaryLanguageDirective()
            if !directive.isEmpty {
                guidance.extra = guidance.extra.isEmpty ? directive : guidance.extra + "\n\n" + directive
            }
            return guidance
        }
    }
}
