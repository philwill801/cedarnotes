import Foundation
import SwiftUI

// Voice typing extras: history with auto-delete, app-aware styles, auto-added words.

struct DictationEntry: Codable, Equatable, Identifiable {
    var id = UUID()
    var date: Date
    var app: String
    var text: String
}

enum DictationHistory {
    static let key = "cedarnotes.vt.history"
    static let daysKey = "cedarnotes.vt.history.days"   // 0 = keep nothing
    static var retentionDays: Int {
        get { UserDefaults.standard.object(forKey: daysKey) as? Int ?? 7 }
        set { UserDefaults.standard.set(newValue, forKey: daysKey) }
    }

    static func prune(_ entries: [DictationEntry], now: Date, days: Int) -> [DictationEntry] {
        guard days > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        return entries.filter { $0.date >= cutoff }
    }

    static func load() -> [DictationEntry] {
        guard let d = UserDefaults.standard.data(forKey: key), let e = try? JSONDecoder().decode([DictationEntry].self, from: d) else { return [] }
        return prune(e, now: Date(), days: retentionDays)
    }

    static func record(text: String, app: String) {
        guard retentionDays > 0 else { return }
        var e = load()
        e.insert(DictationEntry(date: Date(), app: app, text: text), at: 0)
        if e.count > 200 { e = Array(e.prefix(200)) }
        if let d = try? JSONEncoder().encode(e) { UserDefaults.standard.set(d, forKey: key) }
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

enum AppStyleRules {
    /// One rule per line: "Slack = casual". Returns the style for an app name, or the default.
    static func style(forApp app: String, rules: String, fallback: DictationStyle) -> DictationStyle {
        let a = app.lowercased()
        for line in rules.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            if parts.count == 2, !parts[0].isEmpty, a.contains(parts[0]), let s = DictationStyle(rawValue: parts[1]) { return s }
        }
        return fallback
    }
    static let key = "cedarnotes.vt.appstyles"
    static var rules: String {
        get { UserDefaults.standard.string(forKey: key) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

enum AutoWords {
    /// Proper-looking words (capitalized mid-sentence or CamelCase) in a transcript that the
    /// dictionary does not know yet. Suggestions only; nothing is added silently.
    static func suggestions(from text: String, knownDictionary: [VoiceTypingCleanup.Entry], limit: Int = 20) -> [String] {
        let known = Set(knownDictionary.map { $0.to.lowercased() })
        var counts: [String: Int] = [:]
        for sentence in text.split(whereSeparator: { ".!?\n".contains($0) }) {
            let words = sentence.split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters) }
            for (i, w) in words.enumerated() where w.count >= 3 {
                let camel = w.dropFirst().contains { $0.isUppercase } && w.first?.isLetter == true
                let proper = i > 0 && w.first?.isUppercase == true && w != "I" && !w.allSatisfy({ $0.isUppercase }) 
                if (camel || proper) && !known.contains(w.lowercased()) { counts[w, default: 0] += 1 }
            }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit).map { $0.key }
    }
}

enum AutoWordsStore {
    /// Names found in the last few finished calls that the dictionary lacks.
    static func fromRecentCalls(known: [VoiceTypingCleanup.Entry], calls: Int = 8) -> [String] {
        let recent = Database.shared.meetings().filter { $0.status == "done" }.prefix(calls)
        let text = recent.map { Database.shared.transcript(meetingId: $0.id) }.joined(separator: "\n")
        return AutoWords.suggestions(from: text, knownDictionary: known)
    }
    /// The dictionary text with "word => word" appended (kept as typed so heard-as-spelled words are biased).
    static func appended(_ dictionaryText: String, word: String) -> String {
        let line = "\(word) => \(word)"
        if dictionaryText.contains(line) { return dictionaryText }
        return dictionaryText.isEmpty || dictionaryText.hasSuffix("\n") ? dictionaryText + line : dictionaryText + "\n" + line
    }
}

struct VoiceTypingExtrasSection: View {
    @ObservedObject private var settings = VoiceTypingSettings.shared
    @State private var suggestions: [String] = []
    @State private var rules = AppStyleRules.rules
    @State private var days = DictationHistory.retentionDays
    @State private var entries = DictationHistory.load()
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Style per app").font(.headline)
            Text("One per line: app name = casual, formal or bullets. Example: Slack = casual").font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $rules).font(.system(.body, design: .monospaced)).frame(height: 70)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.3)))
                .onChange(of: rules) { _, v in AppStyleRules.rules = v }
            Text("Names to add").font(.headline).padding(.top, 4)
            Text("Names that showed up in your recent calls and are not in your dictionary yet.").font(.callout).foregroundStyle(.secondary)
            if suggestions.isEmpty { Text("None right now.").font(.callout).foregroundStyle(.secondary) }
            ForEach(suggestions, id: \.self) { w in
                HStack { Text(w); Spacer()
                    Button("Add") { settings.dictionaryText = AutoWordsStore.appended(settings.dictionaryText, word: w); suggestions.removeAll { $0 == w } }
                        .controlSize(.small) }
            }
            Text("Dictation history").font(.headline).padding(.top, 4)
            Picker("Keep for", selection: $days) {
                Text("Don't keep").tag(0); Text("1 day").tag(1); Text("7 days").tag(7); Text("30 days").tag(30)
            }
            .frame(maxWidth: 260)
            .onChange(of: days) { _, v in DictationHistory.retentionDays = v; entries = DictationHistory.load() }
            ForEach(entries.prefix(10)) { e in
                HStack(alignment: .top) {
                    Text(e.text).font(.callout).lineLimit(2)
                    Spacer()
                    Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(e.text, forType: .string) }
                        .controlSize(.small)
                }
            }
            if !entries.isEmpty { Button("Clear history") { DictationHistory.clear(); entries = [] }.controlSize(.small) }
        }
        .onAppear { suggestions = AutoWordsStore.fromRecentCalls(known: settings.dictionary) }
    }
}

enum VoiceTypingExtrasTests {
    static func run() -> [(String, Bool)] {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let old = DictationEntry(date: now.addingTimeInterval(-8 * 86400), app: "Mail", text: "old")
        let fresh = DictationEntry(date: now.addingTimeInterval(-86400), app: "Mail", text: "new")
        let rules = "Slack = casual\nMail = formal\nbad line\nNotes = nonsense"
        let words = AutoWords.suggestions(from: "I met with Priya about CedarNotes today. Then Priya called Marcus back.", knownDictionary: [VoiceTypingCleanup.Entry(from: "marcus", to: "Marcus")])
        return [
            ("VoiceTyping: history prunes entries older than the retention", DictationHistory.prune([old, fresh], now: now, days: 7) == [fresh]),
            ("VoiceTyping: retention 0 keeps nothing", DictationHistory.prune([fresh], now: now, days: 0).isEmpty),
            ("VoiceTyping: app rule matches by name", AppStyleRules.style(forApp: "Slack", rules: rules, fallback: .bullets) == .casual && AppStyleRules.style(forApp: "Apple Mail", rules: rules, fallback: .casual) == .formal),
            ("VoiceTyping: unknown app or bad rule falls back", AppStyleRules.style(forApp: "Notes", rules: rules, fallback: .bullets) == .bullets),
            ("VoiceTyping: add appends one dictionary line, once", AutoWordsStore.appended("a => b", word: "Priya") == "a => b\nPriya => Priya" && AutoWordsStore.appended("Priya => Priya", word: "Priya") == "Priya => Priya" && AutoWordsStore.appended("", word: "X") == "X => X"),
            ("VoiceTyping: auto-add suggests new names, skips known", words.contains("Priya") && words.contains("CedarNotes") && !words.contains("Marcus")),
        ]
    }
}
