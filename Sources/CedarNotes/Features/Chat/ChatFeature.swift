import SwiftUI

// Area "Chat" (branch feature/chat-recipes): chat across meetings with cited answers,
// saved recipes, and summary rewrite with Undo. Views live in ChatViews.swift,
// storage in ChatModels.swift, retrieval in ChatRetrieval.swift, answering in
// ChatEngine.swift. Edit ONLY files under Features/Chat/.

enum ChatFeature {
    /// Called once at app launch (after the database is open).
    @MainActor static func start() {}
    /// Called when a meeting finishes and its transcript is final.
    @MainActor static func meetingFinished(id: Int64) {}
}

/// Headless checks run by `CedarNotes --features-test` in CI. Return (name, passed).
enum ChatTests {
    @MainActor static func run() -> [(String, Bool)] {
        var r: [(String, Bool)] = []

        // Recipes: defaults, CRUD, `/` filtering
        r.append(("six default recipes, each with a prompt", RecipeStore.defaults.count >= 12 && RecipeStore.defaults.allSatisfy { !$0.prompt.isEmpty && !$0.name.isEmpty }))
        let rec = RecipeStore.saveCustom(name: "ZZ test recipe", prompt: "do a thing")
        r.append(("custom recipe saved and listed", RecipeStore.all().contains { $0.id == rec.id } && RecipeStore.custom().contains { $0.id == rec.id }))
        r.append(("slash filter matches a recipe name", RecipeStore.slashFilter("follow").contains { $0.id == "followup" }))
        r.append(("slash filter empty text lists everything", RecipeStore.slashFilter("").count == RecipeStore.all().count))
        r.append(("slash filter no match is empty", RecipeStore.slashFilter("zzzqqq").isEmpty))
        let exported = RecipeStore.exportJSON([rec, RecipeStore.defaults[0]])
        RecipeStore.deleteCustom(id: rec.id)
        let n1 = exported.map { RecipeStore.importJSON($0) } ?? -1
        r.append(("recipe file export then import adds the custom recipe once, not the built-in", n1 == 1 && RecipeStore.custom().contains { $0.name == "ZZ test recipe" }))
        r.append(("importing the same file again adds nothing", (exported.map { RecipeStore.importJSON($0) } ?? -1) == 0))
        r.append(("importing junk adds nothing", RecipeStore.importJSON(Data("nope".utf8)) == 0))
        for c in RecipeStore.custom() where c.name == "ZZ test recipe" { RecipeStore.deleteCustom(id: c.id) }
        r.append(("custom recipe deleted", !RecipeStore.all().contains { $0.id == rec.id }))

        // Seeded meetings (cleaned up at the end)
        let a = Database.shared.createImportedMeeting(title: "ZZ Acme pricing review", appName: "Zoom", startedAt: Date(timeIntervalSince1970: 1_000_000), endedAt: Date(timeIntervalSince1970: 1_003_000))
        Database.shared.addSegment(meetingId: a, t: 12, channel: "You", text: "Let's talk about the Acme pricing proposal and the discount they asked for")
        Database.shared.addSegment(meetingId: a, t: 44, channel: "Others", text: "We can approve a ten percent discount if they sign before Friday")
        let b = Database.shared.createImportedMeeting(title: "ZZ soccer practice", appName: "Manual", startedAt: Date(timeIntervalSince1970: 2_000_000), endedAt: Date(timeIntervalSince1970: 2_003_000))
        Database.shared.addSegment(meetingId: b, t: 5, channel: "You", text: "Practice moved to the indoor field, bring water and cleats")
        NotesStore.setNotes(meetingId: b, "remember orange slices")
        defer {
            Database.shared.deleteMeeting(id: a)
            Database.shared.deleteMeeting(id: b)
            NotesStore.setNotes(meetingId: b, "")
        }

        // Retrieval: right meeting first, scope filtering, notes searchable
        let seeded = Database.shared.meetings().filter { $0.id == a || $0.id == b }
        let allP = ChatRetrieval.passages(scope: .all, meetings: seeded,
                                          segmentsFor: { Database.shared.segments(meetingId: $0) },
                                          notesFor: { NotesStore.notes(meetingId: $0) })
        let ranked = ChatRetrieval.rank(query: "acme discount pricing", passages: allP)
        r.append(("retrieval ranks the seeded meeting first", ranked.first?.0.meetingId == a))
        r.append(("no-match query ranks nothing", ChatRetrieval.rank(query: "zzzqkqxv", passages: allP).isEmpty))
        let scoped = ChatRetrieval.load(scope: .meeting(b))
        r.append(("scope filtering keeps only that meeting", !scoped.isEmpty && scoped.allSatisfy { $0.meetingId == b }))
        let multi = ChatRetrieval.load(scope: .meetings([b]))
        r.append(("selection scope matches a list of ids", !multi.isEmpty && multi.allSatisfy { $0.meetingId == b }))
        r.append(("private notes are searchable", ChatRetrieval.rank(query: "orange slices", passages: allP).first?.0.kind == .notes))

        // Fallback answer quotes a line with its timestamp
        if let fb = ChatEngine.fallbackAnswer(ranked: ranked, limit: 2) {
            r.append(("fallback quotes a line with its timestamp", fb.contains("00:00:12") && fb.contains("Acme pricing proposal")))
        } else {
            r.append(("fallback quotes a line with its timestamp", false))
        }
        r.append(("citations carry the call's date, and answers and context show it", ChatEngine.citations(from: ranked).allSatisfy { $0.date != nil } && ChatEngine.contextString(ranked: ranked).contains(ChatEngine.dateLabel(ranked[0].0.startedAt)) && (ChatEngine.fallbackAnswer(ranked: ranked, limit: 1) ?? "").contains(ChatEngine.dateLabel(ranked[0].0.startedAt))))
        r.append(("citations point at the meeting and time", ChatEngine.citations(from: ranked).first.map { $0.meetingId == a && $0.t == 12 } ?? false))

        // Rewrite then Undo restores the original summary
        Database.shared.setSummary(meetingId: a, summary: "ORIGINAL SUMMARY")
        let applied = ChatEngine.applyRewrite(meetingId: a, newText: "REWRITTEN SUMMARY")
        let afterRewrite = Database.shared.meetings().first { $0.id == a }?.summary
        let undone = ChatEngine.undoSummaryRewrite(meetingId: a)
        let afterUndo = Database.shared.meetings().first { $0.id == a }?.summary
        r.append(("rewrite then undo restores the original", applied && undone && afterRewrite == "REWRITTEN SUMMARY" && afterUndo == "ORIGINAL SUMMARY" && !ChatEngine.canUndo(meetingId: a)))

        // History round trip
        let key = "test.\(UUID().uuidString)"
        ChatStore.append(key, ChatMessage(id: "1", role: "user", text: "hello", engine: nil, citations: []))
        r.append(("chat history round trip", ChatStore.history(key).first?.text == "hello"))
        ChatStore.clearHistory(key)
        r.append(("chat history cleared", ChatStore.history(key).isEmpty))
        return r
    }
}
