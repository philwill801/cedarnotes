import Foundation

/// A saved chat prompt (Granola "recipe"): a name plus the prompt it sends.
struct ChatRecipe: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var prompt: String
    var builtin: Bool = false
}

enum RecipeStore {
    static let area = "chat"

    /// Built-in recipes, always available.
    static let defaults: [ChatRecipe] = [
        ChatRecipe(id: "followup", name: "Follow-up email", prompt: "Draft a short follow-up email for this meeting: thank them, recap the key points, and list the action items with owners. Plain text, no subject line unless one was agreed.", builtin: true),
        ChatRecipe(id: "actions", name: "Action items", prompt: "List every action item from these meeting notes as \"- [owner] task (when)\". Use a speaker name as owner when it is clear, otherwise mark the owner as unclear.", builtin: true),
        ChatRecipe(id: "decisions", name: "Decisions", prompt: "List the decisions made in these meetings, each as one bullet with a short line of context.", builtin: true),
        ChatRecipe(id: "weekly", name: "Weekly recap", prompt: "Summarize these meetings as a weekly recap: main themes, decisions, and open action items.", builtin: true),
        ChatRecipe(id: "prep", name: "Prep for the next call", prompt: "Based on these meetings, draft a brief for the next call with the same people: what was discussed, what is still open, and questions to ask.", builtin: true),
        ChatRecipe(id: "todos", name: "My to-dos", prompt: "List every action item that is mine (the \"You\" speaker) from these meetings, grouped by meeting, newest first, each as \"- task (when)\".", builtin: true),
        ChatRecipe(id: "coach", name: "Coach me", prompt: "Act as a direct but kind coach. From these meetings, tell me what I did well, where I got in my own way, and one habit to practice before the next call.", builtin: true),
        ChatRecipe(id: "blindspots", name: "Blind spots", prompt: "What did I miss, avoid or leave unresolved in these meetings? List risks, unanswered questions and things people hinted at but did not say outright.", builtin: true),
        ChatRecipe(id: "update", name: "Write a status update", prompt: "Write a short status update I can send to my team from these meetings: progress, blockers, decisions, and what happens next. Plain text.", builtin: true),
        ChatRecipe(id: "quotes", name: "Notable quotes", prompt: "Pull the most notable things other people said in these meetings, each as a short quote with who said it and the context.", builtin: true),
        ChatRecipe(id: "sales", name: "Sales qualification", prompt: "From these meetings, fill in: budget, authority, need, timeline, competitors, objections and next step. Write \"not discussed\" where it did not come up.", builtin: true),
        ChatRecipe(id: "feedback", name: "Feedback on how I ran the call", prompt: "Give honest feedback on how I (the \"You\" speaker) ran this meeting: clarity, listening, and time use. End with one concrete thing to do better next time.", builtin: true),
    ]

    static func custom() -> [ChatRecipe] {
        FeatureKV.list(area, prefix: "recipe.").compactMap { try? JSONDecoder().decode(ChatRecipe.self, from: Data($0.1.utf8)) }
    }
    static func all() -> [ChatRecipe] { defaults + custom() }

    @discardableResult
    static func saveCustom(name: String, prompt: String, id: String? = nil) -> ChatRecipe {
        let rid = id ?? "custom-" + UUID().uuidString.prefix(8).lowercased()
        let r = ChatRecipe(id: rid, name: name, prompt: prompt)
        FeatureKV.setJSON(area, "recipe." + rid, r)
        return r
    }
    static func deleteCustom(id: String) { FeatureKV.delete(area, "recipe." + id) }

    // MARK: share by file

    /// The custom recipes as a small JSON file other CedarNotes users can import.
    static func exportJSON(_ recipes: [ChatRecipe]) -> Data? {
        struct Item: Codable { var name: String; var prompt: String }
        struct File: Codable { var format: String; var recipes: [Item] }
        let file = File(format: "cedarnotes-recipes-1", recipes: recipes.filter { !$0.builtin }.map { Item(name: $0.name, prompt: $0.prompt) })
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(file)
    }

    /// Adds the recipes from a file made by exportJSON. Returns how many were added;
    /// recipes with a name you already have are skipped.
    @discardableResult
    static func importJSON(_ data: Data) -> Int {
        struct Item: Codable { var name: String; var prompt: String }
        struct File: Codable { var format: String; var recipes: [Item] }
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.format == "cedarnotes-recipes-1" else { return 0 }
        var have = Set(all().map { $0.name.lowercased() })
        var added = 0
        for item in file.recipes.prefix(100) {
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = item.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !prompt.isEmpty, name.count <= 80, prompt.count <= 4000, !have.contains(name.lowercased()) else { continue }
            saveCustom(name: name, prompt: prompt)
            have.insert(name.lowercased())
            added += 1
        }
        return added
    }

    /// The `/` menu: recipes whose name contains the text after the slash (all when empty).
    static func slashFilter(_ text: String) -> [ChatRecipe] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        return all().filter { q.isEmpty || $0.name.lowercased().contains(q) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Which meetings a chat question runs over.
enum ChatScope: Hashable {
    case all
    case meeting(Int64)
    case meetings(Set<Int64>)
}

/// One line in a chat conversation.
struct ChatMessage: Codable, Identifiable, Hashable {
    var id: String
    var role: String // "user" or "assistant"
    var text: String
    var engine: String?
    var citations: [ChatCitation]
}

/// A meeting + timestamp an answer was built from.
struct ChatCitation: Codable, Identifiable, Hashable {
    var id: String
    var meetingId: Int64
    var title: String
    var t: TimeInterval?
    var quote: String
    var date: Date? = nil
}

/// Conversation persistence and summary-rewrite undo, in the shared kv store.
enum ChatStore {
    static let area = "chat"

    static func history(_ key: String) -> [ChatMessage] {
        FeatureKV.getJSON(area, "history." + key, as: [ChatMessage].self) ?? []
    }
    static func append(_ key: String, _ msg: ChatMessage) {
        var h = history(key)
        h.append(msg)
        if h.count > 100 { h = Array(h.suffix(100)) }
        FeatureKV.setJSON(area, "history." + key, h)
    }
    static func clearHistory(_ key: String) { FeatureKV.delete(area, "history." + key) }

    // Summary-rewrite undo stack (per meeting, capped).
    static func pushSummaryBackup(meetingId: Int64, _ summary: String) {
        var s = backups(meetingId)
        s.append(summary)
        if s.count > 10 { s = Array(s.suffix(10)) }
        FeatureKV.setJSON(area, "summarybackup.\(meetingId)", s)
    }
    static func popSummaryBackup(meetingId: Int64) -> String? {
        var s = backups(meetingId)
        guard let last = s.popLast() else { return nil }
        if s.isEmpty { FeatureKV.delete(area, "summarybackup.\(meetingId)") } else { FeatureKV.setJSON(area, "summarybackup.\(meetingId)", s) }
        return last
    }
    static func backups(_ meetingId: Int64) -> [String] {
        FeatureKV.getJSON(area, "summarybackup.\(meetingId)", as: [String].self) ?? []
    }
}
