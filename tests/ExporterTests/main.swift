import Foundation

// Test harness for NotesExporter (compiles with the real Swift toolchain).
var failures = 0

func check(_ condition: Bool, _ label: String) {
    if condition {
        print("PASS: \(label)")
    } else {
        print("FAIL: \(label)")
        failures += 1
    }
}

let start = Date(timeIntervalSince1970: 1_764_500_000)
let end = start.addingTimeInterval(1920) // 32 minutes
let meeting = ExportMeeting(
    title: "Q3 Planning / Review: \"final\"",
    appName: "Zoom",
    startedAt: start,
    endedAt: end,
    summary: "Discussed revenue and churn.",
    segments: [
        ExportSegment(t: 0, channel: "You", text: "Let's start."),
        ExportSegment(t: 65, channel: "Justin", text: "Revenue is up.")
    ]
)
let noSummary = ExportMeeting(
    title: "Quick sync",
    appName: "Granola",
    startedAt: start,
    endedAt: nil,
    summary: "",
    segments: [ExportSegment(t: 5, channel: "Note", text: "Deck quotes due Friday.")]
)

// Markdown
let md = NotesExporter.markdown(meeting)
check(md.contains("title: \"Q3 Planning / Review:"), "md frontmatter title")
check(md.contains("source: Zoom"), "md frontmatter source")
check(md.contains("duration_minutes: 32"), "md duration minutes")
check(md.contains("# Q3 Planning"), "md heading")
check(md.contains("## Summary\n\nDiscussed revenue and churn."), "md summary section")
check(md.contains("[00:00:00] You: Let's start."), "md transcript line with clock")
check(md.contains("[00:01:05] Justin: Revenue is up."), "md second transcript line")

let md2 = NotesExporter.markdown(noSummary)
check(!md2.contains("## Summary"), "no summary section when empty")
check(!md2.contains("duration_minutes"), "no duration when open-ended")

// JSON round trip
do {
    let data = try NotesExporter.jsonDocument([meeting, noSummary])
    let parsed = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    check(parsed?.count == 2, "json has 2 meetings")
    let first = parsed?.first
    check(first?["title"] as? String == meeting.title, "json title")
    check((first?["segments"] as? [[String: Any]])?.count == 2, "json segments")
    let seg = (first?["segments"] as? [[String: Any]])?.first
    check(seg?["channel"] as? String == "You", "json segment channel")
    check(seg?["t"] as? Double == 0, "json segment t")
    check(first?["startedAt"] as? String != nil, "json startedAt ISO")
} catch {
    check(false, "json encodes: \(error)")
}

// Filenames
let name = NotesExporter.filename(meeting)
check(name.hasSuffix(".md"), "filename md extension")
check(!name.contains("/") && !name.contains(":") && !name.contains("\""), "filename sanitized: \(name)")
check(name.contains("Q3 Planning"), "filename keeps title")
let empty = ExportMeeting(title: "///", appName: "Note", startedAt: start, endedAt: nil, summary: "", segments: [])
check(NotesExporter.filename(empty).contains("meeting"), "filename fallback for empty title")

// Clock
check(NotesExporter.clock(0) == "00:00:00", "clock zero")
check(NotesExporter.clock(3661) == "01:01:01", "clock hours")
check(NotesExporter.clock(-5) == "00:00:00", "clock clamps negative")

print(failures == 0 ? "ALL EXPORTER TESTS PASSED" : "\(failures) FAILURES")
exit(failures == 0 ? 0 : 1)
