import SwiftUI
import AppKit

// Deal calls (seller / broker): pull the numbers into a one-page memo and file the
// call under a folder for the target. Pure text work, all on this Mac.

enum DealMemo {
    struct Fields: Equatable {
        var arr = "", growth = "", churn = "", ebitda = "", askingPrice = "", terms = ""
        var redFlags: [String] = []
        var questions: [String] = []
        var nextSteps: [String] = []
    }

    static let headings = ["TARGET", "ARR AND REVENUE", "GROWTH", "CHURN AND RETENTION", "EBITDA AND PROFIT", "ASKING PRICE AND TERMS", "RED FLAGS", "QUESTIONS FOR NEXT CALL", "NEXT STEPS"]

    /// Splits a template-shaped summary into sections keyed by their capitalised heading.
    static func sections(_ summary: String) -> [String: [String]] {
        var out: [String: [String]] = [:]
        var current: String?
        for raw in summary.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let bare = line.trimmingCharacters(in: CharacterSet(charactersIn: ":*# ")).uppercased()
            if let h = headings.first(where: { bare == $0 || bare.hasPrefix($0 + " (") }) { current = h; out[h] = out[h] ?? []; continue }
            guard let c = current else { continue }
            var item = line
            if item.hasPrefix("- ") || item.hasPrefix("* ") || item.hasPrefix("• ") { item = String(item.dropFirst(2)) }
            if item.lowercased() == "none." || item.lowercased() == "none" { continue }
            out[c, default: []].append(item)
        }
        return out
    }

    /// First money-like figure ("$4.2M", "$850k", "4.2 million", "12%") in text near any of the keywords.
    static func figure(in text: String, near keywords: [String], percent: Bool = false) -> String {
        let pattern = percent
            ? #"\b\d{1,3}(?:\.\d+)?\s?(?:%|percent)"#
            : #"\$\s?\d[\d,]*(?:\.\d+)?\s?(?:[kKmMbB]\b|million|billion|thousand)?|\b\d[\d,]*(?:\.\d+)?\s?(?:million|billion|thousand)\b"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return "" }
        for sentence in text.components(separatedBy: CharacterSet(charactersIn: ".?!\n")) {
            let low = sentence.lowercased()
            guard keywords.contains(where: { low.contains($0) }) else { continue }
            let ns = sentence as NSString
            if let m = re.firstMatch(in: sentence, range: NSRange(location: 0, length: ns.length)) {
                return ns.substring(with: m.range).trimmingCharacters(in: .whitespaces)
            }
        }
        return ""
    }

    static func fields(summary: String, transcript: String) -> Fields {
        let s = sections(summary)
        func joined(_ k: String) -> String { (s[k] ?? []).joined(separator: "; ") }
        var f = Fields()
        f.arr = joined("ARR AND REVENUE"); f.growth = joined("GROWTH"); f.churn = joined("CHURN AND RETENTION")
        f.ebitda = joined("EBITDA AND PROFIT"); f.askingPrice = joined("ASKING PRICE AND TERMS")
        f.redFlags = s["RED FLAGS"] ?? []; f.questions = s["QUESTIONS FOR NEXT CALL"] ?? []; f.nextSteps = s["NEXT STEPS"] ?? []
        // Gaps in the notes are filled from what was literally said, when a figure sits next to the keyword.
        if f.arr.isEmpty { f.arr = figure(in: transcript, near: ["arr", "annual recurring", "recurring revenue", "revenue"]) }
        if f.ebitda.isEmpty { f.ebitda = figure(in: transcript, near: ["ebitda", "sde", "profit", "earnings"]) }
        if f.askingPrice.isEmpty { f.askingPrice = figure(in: transcript, near: ["asking", "price", "valuation", "multiple"]) }
        if f.churn.isEmpty { f.churn = figure(in: transcript, near: ["churn", "retention"], percent: true) }
        if f.growth.isEmpty { f.growth = figure(in: transcript, near: ["growth", "growing", "year over year", "yoy"], percent: true) }
        return f
    }

    static func memo(target: String, date: Date, fields f: Fields) -> String {
        func row(_ k: String, _ v: String) -> String { "| \(k) | \(v.isEmpty ? "not discussed" : v) |\n" }
        func list(_ items: [String]) -> String { items.isEmpty ? "- none noted\n" : items.map { "- " + $0 }.joined(separator: "\n") + "\n" }
        let df = DateFormatter(); df.dateStyle = .medium
        var out = "# Deal memo: \(target)\n\(df.string(from: date))\n\n| Item | Detail |\n|---|---|\n"
        out += row("ARR / revenue", f.arr) + row("Growth", f.growth) + row("Churn / retention", f.churn)
        out += row("EBITDA / profit", f.ebitda) + row("Asking price and terms", f.askingPrice)
        out += "\n## Red flags\n" + list(f.redFlags)
        out += "\n## Questions for the next call\n" + list(f.questions)
        out += "\n## Next steps\n" + list(f.nextSteps)
        return out
    }

    static func folderName(for target: String) -> String {
        "Deal: " + target.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Files a call under "Deal: <target>", creating the folder once.
    @discardableResult
    static func file(meetingId: Int64, target: String) -> LibraryFolder? {
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let name = folderName(for: t)
        let folder = LibraryStore.folders().first { $0.name.lowercased() == name.lowercased() } ?? LibraryStore.createFolder(name: name)
        LibraryStore.add(meetingId: meetingId, to: folder.id)
        return folder
    }

    static func tests() -> [(String, Bool)] {
        let summary = """
        TARGET
        - Acme Analytics, B2B dashboards
        ARR AND REVENUE
        - $4.2M ARR, 80% recurring
        GROWTH
        None.
        CHURN AND RETENTION
        - 6% annual logo churn
        EBITDA AND PROFIT
        None.
        ASKING PRICE AND TERMS (as stated)
        - $16M, 30% seller note
        RED FLAGS
        - One customer is 35% of revenue
        - Founder leaving after 3 months
        QUESTIONS FOR NEXT CALL
        - Why did Q2 dip?
        NEXT STEPS
        - [Alex] request the data room
        """
        let transcript = "Growth has been around 40% year over year. Our EBITDA last year was about $900k. We talked about other things."
        let f = fields(summary: summary, transcript: transcript)
        let m = memo(target: "Acme Analytics", date: Date(timeIntervalSince1970: 0), fields: f)
        let empty = memo(target: "X", date: Date(timeIntervalSince1970: 0), fields: Fields())
        let before = LibraryStore.folders().count
        let meetingId = Database.shared.createMeeting(appName: "Test", title: "Deal test")
        let fo1 = file(meetingId: meetingId, target: "ZZ Deal Test Co")
        let fo2 = file(meetingId: meetingId, target: "zz deal test co")
        let sameFolder = fo1 != nil && fo1?.id == fo2?.id
        let member = fo1.map { LibraryStore.meetingIds(in: $0.id).contains(meetingId) } ?? false
        if let f1 = fo1 { LibraryStore.deleteFolder(id: f1.id) }
        Database.shared.deleteMeeting(id: meetingId)
        return [
            ("Deal: sections are read from the template summary", f.arr == "$4.2M ARR, 80% recurring" && f.churn == "6% annual logo churn" && f.redFlags.count == 2 && f.nextSteps == ["[Alex] request the data room"]),
            ("Deal: 'None.' sections are filled from figures said next to the keyword", f.growth == "40%" && f.ebitda == "$900k"),
            ("Deal: asking price and terms are kept as written", f.askingPrice == "$16M, 30% seller note"),
            ("Deal: memo has the table, red flags and next steps", m.contains("| ARR / revenue | $4.2M ARR, 80% recurring |") && m.contains("- One customer is 35% of revenue") && m.contains("## Next steps")),
            ("Deal: nothing said shows 'not discussed', never a guess", empty.contains("| EBITDA / profit | not discussed |") && empty.contains("- none noted")),
            ("Deal: figure finder ignores sentences without the keyword", figure(in: "We sold 500 units. Price is $2M.", near: ["ebitda"]) == ""),
            ("Deal: one folder per target, matched ignoring case, call is filed in it", sameFolder && member && LibraryStore.folders().count == before),
            ("Deal: seller and broker templates exist with the deal sections", ["seller-call", "broker-call"].allSatisfy { id in NoteTemplates.builtins.first { $0.id == id }?.instructions.contains("RED FLAGS") == true }),
        ]
    }
}

struct DealMemoSection: View {
    @EnvironmentObject private var state: AppState
    let meeting: Meeting
    @State private var target = ""
    @State private var memo = ""
    @State private var note = ""
    var body: some View {
        if meeting.status == "done", !meeting.summary.isEmpty {
            DisclosureGroup("Deal memo") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Target company", text: $target).textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Build memo") {
                            let t = target.trimmingCharacters(in: .whitespaces).isEmpty ? meeting.title : target
                            let f = DealMemo.fields(summary: meeting.summary, transcript: Database.shared.transcript(meetingId: meeting.id))
                            memo = DealMemo.memo(target: t, date: meeting.startedAt, fields: f)
                            note = ""
                        }
                        Button("File under target folder") {
                            if DealMemo.file(meetingId: meeting.id, target: target) != nil {
                                note = "Filed under \(DealMemo.folderName(for: target))."
                                state.reloadMeetings()
                            }
                            else { note = "Type the target company first." }
                        }
                        if !memo.isEmpty {
                            Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(memo, forType: .string) }
                            Button("Save .md…") {
                                let p = NSSavePanel(); p.nameFieldStringValue = "Deal memo \(target.isEmpty ? meeting.title : target).md"
                                if p.runModal() == .OK, let u = p.url { try? memo.write(to: u, atomically: true, encoding: .utf8) }
                            }
                        }
                    }
                    .controlSize(.small)
                    if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
                    if !memo.isEmpty { Text(memo).font(.system(.callout, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    Text("Tip: pick the Seller call or Broker call template before summarising so the numbers are captured.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
        }
    }
}
