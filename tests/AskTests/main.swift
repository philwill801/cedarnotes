import Foundation

var failures = 0
func check(_ name: String, _ ok: Bool) {
    print("\(ok ? "PASS" : "FAIL"): \(name)")
    if !ok { failures += 1 }
}

// stamp formatting
check("stamp formats m:ss", AskTranscript.stamp(65) == "[1:05]")
check("stamp nil is a dash placeholder", AskTranscript.stamp(nil) == "[--:--]")
check("stamp clamps negatives", AskTranscript.stamp(-3) == "[0:00]")

// build: labels and order preserved
let entries = [
    AskTranscript.Entry(channel: "You", t: 0, text: "first"),
    AskTranscript.Entry(channel: "Others", t: 5, text: "second"),
]
let built = AskTranscript.build(entries: entries)
check("build keeps speaker labels and order", built == "[0:00] You: first\n[5:00] Others: second")

// build: blank entries dropped
check("build drops blank entries",
      AskTranscript.build(entries: [AskTranscript.Entry(channel: "You", t: 0, text: "  ")]) == "")

// build: under cap untouched
check("under cap unchanged", AskTranscript.build(entries: entries, cap: 10000) == built)

// build: over cap keeps head and tail with an omission marker
let long = (0..<2000).map {
    AskTranscript.Entry(channel: "You", t: TimeInterval($0), text: "word\($0) " + String(repeating: "x", count: 10))
}
let windowed = AskTranscript.build(entries: long, cap: 4000)
check("windowed within cap", windowed.count <= 4000)
check("windowed keeps head", windowed.hasPrefix("[0:00] You: word0"))
check("windowed marks omission", windowed.contains("omitted"))
check("windowed keeps tail", windowed.contains("word1999"))

exit(failures == 0 ? 0 : 1)
