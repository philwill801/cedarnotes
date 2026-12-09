import Foundation

/// A summary template: a name and the instructions that shape the notes.
struct NoteTemplate: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var instructions: String
    var builtin: Bool = false
    var favorite: Bool = false
}

enum NoteTemplates {
    private static func t(_ id: String, _ name: String, _ sections: String) -> NoteTemplate {
        NoteTemplate(id: id, name: name, instructions: """
        You write meeting notes from a transcript with speaker labels. Use exactly these sections, in order, as plain text headings in capitals, each followed by bullet points. Write "None." for a section with nothing. No preamble.
        \(sections)
        Keep it tight. Use speaker names when clear.
        """, builtin: true)
    }

    static let builtins: [NoteTemplate] = [
        t("general", "General", "SUMMARY (3-5 bullets)\nDECISIONS\nACTION ITEMS (as \"- [owner] task\")"),
        t("one-on-one", "1:1", "UPDATES (what each person shared)\nFEEDBACK\nBLOCKERS\nACTION ITEMS (as \"- [owner] task\")"),
        t("standup", "Standup", "DONE SINCE LAST TIME (by person)\nPLANNED NEXT (by person)\nBLOCKERS"),
        t("sales-call", "Sales call", "PROSPECT AND CONTEXT\nNEEDS AND PAIN POINTS\nOBJECTIONS\nBUDGET AND TIMELINE\nNEXT STEPS (as \"- [owner] task\")"),
        t("interview", "Interview", "CANDIDATE BACKGROUND\nSTRENGTHS\nCONCERNS\nQUESTIONS THEY ASKED\nRECOMMENDATION AND NEXT STEPS"),
        t("customer-discovery", "Customer discovery", "WHO THEY ARE\nCURRENT WORKFLOW\nPROBLEMS AND FRUSTRATIONS\nNOTABLE QUOTES\nOPPORTUNITIES\nFOLLOW-UPS"),
        t("project-update", "Project update", "STATUS\nPROGRESS SINCE LAST UPDATE\nRISKS AND BLOCKERS\nDECISIONS\nACTION ITEMS (as \"- [owner] task\")"),
        t("board", "Board meeting", "TOPICS DISCUSSED\nDECISIONS AND VOTES\nOPEN QUESTIONS\nACTION ITEMS (as \"- [owner] task\")"),
        t("brainstorm", "Brainstorm", "IDEAS RAISED\nMOST PROMISING\nCONCERNS\nNEXT STEPS"),
        t("retro", "Retrospective", "WHAT WENT WELL\nWHAT DID NOT GO WELL\nWHAT TO CHANGE\nACTION ITEMS (as \"- [owner] task\")"),
        t("user-interview", "User interview", "PARTICIPANT AND CONTEXT\nGOALS AND TASKS\nPAIN POINTS\nNOTABLE QUOTES\nINSIGHTS\nFOLLOW-UPS"),
        t("investor-pitch", "Investor pitch", "WHO WAS IN THE ROOM\nWHAT WAS PITCHED\nQUESTIONS AND CONCERNS\nINTEREST LEVEL\nNEXT STEPS (as \"- [owner] task\")"),
        t("kickoff", "Project kickoff", "GOALS AND SCOPE\nROLES\nTIMELINE AND MILESTONES\nRISKS\nACTION ITEMS (as \"- [owner] task\")"),
        t("performance-review", "Performance review", "ACHIEVEMENTS\nAREAS TO GROW\nGOALS FOR NEXT PERIOD\nSUPPORT NEEDED\nFOLLOW-UPS"),
        t("lecture", "Lecture or webinar", "MAIN IDEAS\nKEY TERMS\nEXAMPLES\nQUESTIONS RAISED\nTO STUDY NEXT"),
        t("support-call", "Customer support call", "CUSTOMER AND ISSUE\nWHAT WAS TRIED\nRESOLUTION\nFOLLOW-UPS (as \"- [owner] task\")"),
        t("seller-call", "Deal: seller call", "TARGET (company and what it does)\nARR AND REVENUE (exact figures and period)\nGROWTH (percent and period)\nCHURN AND RETENTION (logo and revenue churn)\nEBITDA AND PROFIT (or SDE)\nASKING PRICE AND TERMS (as stated)\nRED FLAGS (concentration, key people, declining numbers, anything evasive)\nQUESTIONS FOR NEXT CALL\nNEXT STEPS (as \"- [owner] task\")"),
        t("broker-call", "Deal: broker call", "TARGET (company and what it does)\nARR AND REVENUE (exact figures and period)\nGROWTH (percent and period)\nCHURN AND RETENTION (logo and revenue churn)\nEBITDA AND PROFIT (or SDE)\nASKING PRICE AND TERMS (as stated, including broker fee and process)\nRED FLAGS (concentration, key people, declining numbers, anything evasive)\nQUESTIONS FOR NEXT CALL\nNEXT STEPS (as \"- [owner] task\")"),
        t("negotiation", "Negotiation", "POSITIONS\nTERMS DISCUSSED\nAGREEMENTS\nOPEN POINTS\nNEXT STEPS (as \"- [owner] task\")"),
    ]
}

enum NotesStore {
    static let area = "notes"

    static func customTemplates() -> [NoteTemplate] {
        NotesStoreKV.list(prefix: "template.").compactMap { try? JSONDecoder().decode(NoteTemplate.self, from: Data($0.1.utf8)) }
    }
    static func allTemplates() -> [NoteTemplate] {
        var all = NoteTemplates.builtins + customTemplates()
        let favs = Set(NotesStoreKV.favorites())
        for i in all.indices { all[i].favorite = favs.contains(all[i].id) }
        return all.sorted { ($0.favorite ? 0 : 1, $0.builtin ? 0 : 1) < ($1.favorite ? 0 : 1, $1.builtin ? 0 : 1) }
    }
    static func template(id: String) -> NoteTemplate? { allTemplates().first { $0.id == id } }

    static func saveCustom(name: String, instructions: String, id: String? = nil) -> NoteTemplate {
        let tid = id ?? "custom-" + UUID().uuidString.prefix(8).lowercased()
        let tpl = NoteTemplate(id: tid, name: name, instructions: instructions)
        NotesStoreKV.setTemplate(tpl)
        return tpl
    }
    static func deleteCustom(id: String) { FeatureKV.delete(area, "template." + id) }
    static func setFavorite(id: String, _ on: Bool) { NotesStoreKV.setFavorite(id: id, on) }

    // Private notes (per meeting) and the template chosen for a meeting.
    static func notes(meetingId: Int64) -> String { FeatureKV.get(area, "notes.\(meetingId)") ?? "" }
    static func setNotes(meetingId: Int64, _ text: String) {
        if text.isEmpty { FeatureKV.delete(area, "notes.\(meetingId)") } else { FeatureKV.set(area, "notes.\(meetingId)", text) }
    }
    static func chosenTemplateId(meetingId: Int64) -> String? { FeatureKV.get(area, "chosen.\(meetingId)") }
    static func setChosenTemplate(meetingId: Int64, id: String?) {
        if let id { FeatureKV.set(area, "chosen.\(meetingId)", id) } else { FeatureKV.delete(area, "chosen.\(meetingId)") }
    }
    static var defaultTemplateId: String {
        get { FeatureKV.get(area, "default") ?? "general" }
        set { FeatureKV.set(area, "default", newValue) }
    }

    /// Guidance for the summarizer: the template structure plus the user's typed notes.
    static func guidance(meetingId: Int64?) -> Summarizer.Guidance {
        var g = Summarizer.Guidance()
        let tid = meetingId.flatMap { chosenTemplateId(meetingId: $0) } ?? defaultTemplateId
        if let tpl = template(id: tid), tid != "general" { g.structure = tpl.instructions }
        if let m = meetingId {
            g.extra = guidanceText(notes: notes(meetingId: m))
        }
        return g
    }

    static func guidanceText(notes: String) -> String {
        let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return "" }
        return "The user typed these private notes during the call. Treat them as what matters most: give their points priority and fill in detail from the transcript.\nUSER NOTES:\n" + String(n.prefix(3000))
    }
}

/// Thin wrappers so call sites stay short.
enum NotesStoreKV {
    static func list(prefix: String) -> [(String, String)] { FeatureKV.list(NotesStore.area, prefix: prefix) }
    static func setTemplate(_ t: NoteTemplate) { FeatureKV.setJSON(NotesStore.area, "template." + t.id, t) }
    static func favorites() -> [String] {
        (FeatureKV.get(NotesStore.area, "favorites") ?? "").split(separator: ",").map(String.init)
    }
    static func setFavorite(id: String, _ on: Bool) {
        var f = Set(favorites())
        if on { f.insert(id) } else { f.remove(id) }
        FeatureKV.set(NotesStore.area, "favorites", f.sorted().joined(separator: ","))
    }
}

// MARK: - Notes helpers

enum NotesMarkdown {
    /// Toggle the checkbox on line `index` ("- [ ]" <-> "- [x]"). Other lines are unchanged.
    static func toggleCheckbox(in text: String, line index: Int) -> String {
        var lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(index) else { return text }
        if lines[index].contains("- [ ]") {
            lines[index] = lines[index].replacingOccurrences(of: "- [ ]", with: "- [x]")
        } else if lines[index].contains("- [x]") {
            lines[index] = lines[index].replacingOccurrences(of: "- [x]", with: "- [ ]")
        }
        return lines.joined(separator: "\n")
    }
    /// Adds a "- [ ] " prefix to a line that has none.
    static func makeCheckbox(in text: String, line index: Int) -> String {
        var lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(index), !lines[index].hasPrefix("- [") else { return text }
        lines[index] = "- [ ] " + lines[index]
        return lines.joined(separator: "\n")
    }
}

// MARK: - Source traceability

enum TraceLinks {
    private static let stop: Set<String> = ["the","and","that","with","this","from","have","for","are","was","were","will","about","they","their","there","what","which","would","could","should","been","into","over","also","then","than","them","you","your","our","but","not","can","has","had","its","all"]

    static func words(_ s: String) -> Set<String> {
        Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 3 && !stop.contains($0) })
    }

    /// Transcript segments that best support one summary line (most shared words first).
    static func sources(for line: String, segments: [Segment], limit: Int = 2) -> [Segment] {
        let w = words(line)
        guard w.count >= 2 else { return [] }
        let scored: [(Segment, Int)] = segments.map { seg in (seg, w.intersection(words(seg.text)).count) }
        return scored.filter { $0.1 >= 2 }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.t < $1.0.t }
            .prefix(limit).map { $0.0 }
    }

    /// The summary lines worth tracing (bullets, not headings).
    static func traceableLines(summary: String) -> [String] {
        summary.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { ($0.hasPrefix("-") || $0.hasPrefix("•") || $0.hasPrefix("*")) && $0.count > 8 }
    }
}
