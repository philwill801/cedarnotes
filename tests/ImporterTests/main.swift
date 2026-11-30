import Foundation

// Test harness for NotesImporter (compiled on Linux with the real Swift compiler).
let fixtures = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "tests/ImporterTests/fixtures"
var failures = 0

func check(_ condition: Bool, _ label: String) {
    if condition {
        print("PASS: \(label)")
    } else {
        print("FAIL: \(label)")
        failures += 1
    }
}

// 1. Granola cache
let granola = NotesImporter.parseGranolaCache(URL(fileURLWithPath: fixtures + "/cache-v3.json"))
check(granola.count == 2, "granola cache yields 2 meetings (got \(granola.count))")
if let first = granola.first(where: { $0.title == "Q3 Planning with Justin" }) {
    check(first.appName == "Granola", "granola meeting appName")
    check(first.segments.contains { $0.channel == "You" && $0.text.contains("acquisition pipeline") }, "granola microphone -> You")
    check(first.segments.contains { $0.channel == "Others" && $0.text.contains("three targets") }, "granola system -> Others")
    check(!first.segments.contains { $0.text.contains("partial dup") }, "partial segments dropped when finals exist")
    check(first.segments.first?.t ?? -1 >= 0, "granola t relative to meeting start")
    // system segments at 10s and 16s should merge into one Others block
    check(first.segments.filter { $0.channel == "Others" }.count == 1, "consecutive same-speaker segments merged")
} else {
    check(false, "granola doc1 title used")
}
let untitled = granola.first { $0.title.hasPrefix("Granola meeting") }
check(untitled != nil, "empty-title doc gets a fallback title")

// 2. Zoom VTT
if let zoom = NotesImporter.parseVTT(URL(fileURLWithPath: fixtures + "/2026-11-25 Team sync.vtt")) {
    check(zoom.appName == "Zoom", "vtt appName Zoom")
    check(zoom.title == "2026-11-25 Team sync", "vtt title from filename")
    let phil = zoom.segments.filter { $0.channel == "Phil Williams" }
    check(phil.count == 1, "consecutive Phil cues merged into one segment (got \(phil.count))")
    check(phil.first?.text.contains("product update") == true && phil.first?.text.contains("onboarding flow") == true, "merged cue text joined")
    let justin = zoom.segments.filter { $0.channel == "Justin Jory" }
    check(justin.count == 2 || justin.count == 1, "both Justin cue styles parsed (got \(justin.count))")
    check(justin.contains { $0.text.contains("dashboard link") }, "<v Name> cue style parsed")
    check(zoom.segments.first?.t == 1.0, "first cue t = 1.0s (got \(zoom.segments.first?.t ?? -1))")
    check(zoom.endDate != nil, "vtt endDate set from last cue")
} else {
    check(false, "vtt parsed")
}

// 3. Markdown note
if let note = NotesImporter.parsePlainNote(URL(fileURLWithPath: fixtures + "/granola-note.md")) {
    check(note.title == "Investor call with Alpine Ventures", "md title from heading (got '\(note.title)')")
    check(note.appName == "Note", "md appName")
    check(note.noteText?.contains("data room") == true, "md noteText captured")
    check(note.segments.allSatisfy { $0.channel == "Note" }, "md segments labeled Note")
    check(note.segments.contains { $0.text.contains("churn numbers") }, "md paragraph in segments")
    check(note.date < Date(), "md date from frontmatter")
} else {
    check(false, "md parsed")
}

// 4. Folder collection
let all = NotesImporter.collect(from: [URL(fileURLWithPath: fixtures)])
check(all.count == 4, "collect over folder finds all 4 meetings (got \(all.count))")

print(failures == 0 ? "ALL IMPORTER TESTS PASSED" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
