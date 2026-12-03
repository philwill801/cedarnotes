import Foundation
import AppKit
import ApplicationServices

/// Real participant names for remote speakers, the way Granola does it: read
/// the participant names and the active-speaker highlight that Zoom, Google
/// Meet (in Chrome) and Microsoft Teams already show in their own windows,
/// through the macOS Accessibility API. Audio and screen pixels are never
/// touched. Needs the Accessibility permission (System Settings > Privacy &
/// Security > Accessibility).

/// One flattened accessibility node: the text a screen reader would read.
struct AXNodeInfo: Equatable {
    var texts: [String]
    var parent: Int?
}

struct SpeakerSnapshot: Equatable {
    var participants: [String] = []   // remote people seen (never you)
    var active: [String] = []         // remote people shown as speaking right now
    var selfName: String?             // your own name as the app shows it
}

enum SpeakerTagParser {
    /// Words that look like a name but are app controls.
    static let notNames: Set<String> = [
        "mute", "unmute", "video", "start video", "stop video", "chat", "participants", "share",
        "share screen", "leave", "more", "reactions", "record", "apps", "whiteboards", "security",
        "people", "raise hand", "lower hand", "end", "meeting", "zoom meeting", "settings",
        "captions", "turn on captions", "present now", "activities", "host tools", "speaker view",
        "gallery view", "everyone", "close", "pin", "unpin", "spotlight", "audio", "camera",
        "microphone", "details", "notes", "copilot", "leave call", "hang up", "see all"
    ]
    static let speakingMarker = try! NSRegularExpression(
        pattern: #"(?i)\b(is speaking|currently speaking|speaking|active speaker|talking)\b"#)
    static let selfMarker = try! NSRegularExpression(pattern: #"(?i)\((me|you|host, me|me, host)\)|\byou\b$"#)
    /// "Dana Reyes, Computer audio unmuted, Video on" / "Dana Reyes, Muted"
    static let tileLine = try! NSRegularExpression(
        pattern: #"(?i)^(.{2,60}?),\s*(computer audio|phone audio|audio|muted|unmuted|video|camera|mic|microphone|speaking|host|presenter|pinned|spotlight)"#)

    static func ns(_ s: String) -> NSRange { NSRange(s.startIndex..., in: s) }

    /// Tidy a candidate into a person name, or nil if it is not one.
    static func cleanName(_ raw: String) -> (name: String, isSelf: Bool)? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSelf = selfMarker.firstMatch(in: s, range: ns(s)) != nil
        s = s.replacingOccurrences(of: #"\s*\((me|you|host|guest|co-host|organizer|presenter|external|unverified)[^)]*\)"#,
                                   with: "", options: [.regularExpression, .caseInsensitive])
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " ,.:;-–—|\u{200E}\u{200F}"))
        guard s.count >= 2, s.count <= 50 else { return nil }
        guard !notNames.contains(s.lowercased()) else { return nil }
        guard s.rangeOfCharacter(from: .letters) != nil else { return nil }
        guard s.range(of: #"^[\p{L}\p{M}][\p{L}\p{M}'’.\- ]*$"#, options: .regularExpression) != nil else { return nil }
        if s.lowercased() == "you" { return nil }
        return (s, isSelf)
    }

    static func parse(_ nodes: [AXNodeInfo]) -> SpeakerSnapshot {
        var snap = SpeakerSnapshot()
        var known: [String] = []
        func add(_ raw: String) {
            guard let c = cleanName(raw) else { return }
            if c.isSelf { if snap.selfName == nil { snap.selfName = c.name }; return }
            if !known.contains(c.name) { known.append(c.name) }
        }
        // Pass 1: participants from tile/roster lines.
        for node in nodes {
            for t in node.texts {
                if let m = tileLine.firstMatch(in: t, range: ns(t)), let r = Range(m.range(at: 1), in: t) {
                    add(String(t[r]))
                }
            }
        }
        // A node whose whole text is a plain name inside a roster/tile is also a participant,
        // but only trust it when a tile line elsewhere established that names are exposed this way.
        // Pass 2: who is speaking.
        for (i, node) in nodes.enumerated() {
            for t in node.texts {
                guard speakingMarker.firstMatch(in: t, range: ns(t)) != nil else { continue }
                // Name in the same string: "Dana Reyes is speaking", "Dana Reyes, speaking", "Speaking: Dana Reyes".
                var found: String?
                let stripped = t.replacingOccurrences(of: speakingMarker.pattern, with: "|", options: [.regularExpression, .caseInsensitive])
                for part in stripped.split(whereSeparator: { "|,:;()".contains($0) }) {
                    if let c = cleanName(String(part)), !c.isSelf, known.contains(c.name) || tileLine.firstMatch(in: t, range: ns(t)) != nil || stripped.contains("|") {
                        found = c.name; break
                    }
                }
                // Otherwise: the indicator is its own node; the name is on a nearby ancestor/sibling.
                if found == nil {
                    var p = node.parent
                    var hops = 0
                    while let pi = p, hops < 4, found == nil {
                        for sib in nodes.indices where sib != i && nodes[sib].parent == pi {
                            for st in nodes[sib].texts { if let c = cleanName(st), known.contains(c.name) { found = c.name; break } }
                            if found != nil { break }
                        }
                        if found == nil { for st in nodes[pi].texts { if let c = cleanName(st), known.contains(c.name) { found = c.name; break } } }
                        p = nodes[pi].parent; hops += 1
                    }
                }
                if let f = found {
                    if !known.contains(f) { known.append(f) }
                    if !snap.active.contains(f) { snap.active.append(f) }
                }
            }
        }
        snap.participants = known
        return snap
    }
}

/// One moment of the call: who the meeting app showed as speaking.
struct SpeakerSample: Equatable {
    var t: TimeInterval
    var active: [String]
}

enum SpeakerNaming {
    struct Outcome: Equatable {
        var renamed: [String: String] = [:]   // old label -> name
        var unresolved: [String] = []         // labels left as they were
        var note: String = ""
    }

    /// Votes for a segment: which names were shown speaking while it was said.
    static func votes(for seg: Segment, end: TimeInterval, samples: [SpeakerSample]) -> [String: Int] {
        var v: [String: Int] = [:]
        // Captions lag speech onset slightly; look 1.5s before the row to 0.5s after its end.
        for s in samples where s.t >= seg.t - 1.5 && s.t <= end + 0.5 && s.active.count == 1 {
            v[s.active[0], default: 0] += 1
        }
        return v
    }

    /// Pure planning step (unit tested): decide new labels for remote segments.
    static func plan(segments: [Segment], samples: [SpeakerSample], participants: [String]) -> (segmentLabels: [Int64: String], outcome: Outcome) {
        var out = Outcome()
        var labels: [Int64: String] = [:]
        let remote = segments.filter { $0.channel != "You" }
        guard !remote.isEmpty else { return (labels, out) }

        // Exactly one other person on the call: every remote row is them.
        if participants.count == 1 {
            for s in remote { labels[s.id] = participants[0] }
            for ch in Set(remote.map { $0.channel }) { out.renamed[ch] = participants[0] }
            out.note = "one other participant"
            return (labels, out)
        }

        let ordered = segments.sorted { $0.t < $1.t }
        func end(of seg: Segment) -> TimeInterval {
            if let next = ordered.first(where: { $0.t > seg.t }) { return min(next.t, seg.t + 20) }
            return seg.t + 10
        }
        let diarized = remote.contains { $0.channel.hasPrefix("Speaker ") }
        if diarized {
            // Aggregate per voice cluster, then name the cluster by majority.
            var perLabel: [String: [String: Int]] = [:]
            for s in remote {
                for (n, c) in votes(for: s, end: end(of: s), samples: samples) { perLabel[s.channel, default: [:]][n, default: 0] += c }
            }
            var taken = Set<String>()
            let labelsByStrength = perLabel.keys.sorted { (perLabel[$0]!.values.max() ?? 0) > (perLabel[$1]!.values.max() ?? 0) }
            for label in labelsByStrength {
                let v = perLabel[label]!
                let total = v.values.reduce(0, +)
                guard let top = v.max(by: { $0.value < $1.value }), total >= 3,
                      Double(top.value) / Double(total) >= 0.6, !taken.contains(top.key) else { continue }
                taken.insert(top.key)
                out.renamed[label] = top.key
            }
            for s in remote { if let n = out.renamed[s.channel] { labels[s.id] = n } }
            out.unresolved = Set(remote.map { $0.channel }).subtracting(out.renamed.keys).sorted()
        } else {
            // One mixed "Others" stream: name each row by who was shown speaking.
            var misses = 0
            for s in remote {
                let v = votes(for: s, end: end(of: s), samples: samples)
                let total = v.values.reduce(0, +)
                if let top = v.max(by: { $0.value < $1.value }), total >= 2, Double(top.value) / Double(total) >= 0.6 {
                    labels[s.id] = top.key
                } else { misses += 1 }
            }
            if misses > 0 { out.unresolved = ["Others"] }
            for n in Set(labels.values) { out.renamed["Others"] = (out.renamed["Others"].map { $0 + ", " + n } ?? n) }
        }
        return (labels, out)
    }

    /// Apply to the database.
    @discardableResult
    static func apply(meetingId: Int64, samples: [SpeakerSample], participants: [String]) -> Outcome {
        let segs = Database.shared.segments(meetingId: meetingId)
        let (labels, outcome) = plan(segments: segs, samples: samples, participants: participants)
        for (id, name) in labels { Database.shared.updateSegmentLabel(id: id, to: name) }
        return outcome
    }
}

/// Polls the meeting app's accessibility tree while a call is recorded.
final class SpeakerTagger: @unchecked Sendable {
    static let meetingApps: [(bundle: String, label: String)] = [
        ("us.zoom.xos", "Zoom"), ("com.microsoft.teams2", "Teams"), ("com.microsoft.teams", "Teams"),
        ("com.google.Chrome", "Meet"), ("com.google.Chrome.canary", "Meet"), ("com.microsoft.edgemac", "Teams web"),
    ]

    static var trusted: Bool { AXIsProcessTrusted() }

    /// Show the system Accessibility prompt (once) when not yet granted.
    @discardableResult
    static func requestAccess() -> Bool {
        let opts = ["AXTrustedCheckOptionPrompt" as CFString: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    private let start: Date
    private let queue = DispatchQueue(label: "cedarnotes.speakertags")
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()
    private var _samples: [SpeakerSample] = []
    private var _participants: [String] = []
    private var _lastAppSeen = ""
    private(set) var polls = 0

    init(start: Date) { self.start = start }

    var samples: [SpeakerSample] { lock.lock(); defer { lock.unlock() }; return _samples }
    var participants: [String] { lock.lock(); defer { lock.unlock() }; return _participants }
    var appSeen: String { lock.lock(); defer { lock.unlock() }; return _lastAppSeen }

    func begin() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: .milliseconds(600))
        t.setEventHandler { [weak self] in self?.poll() }
        timer = t
        t.resume()
    }

    func end() { timer?.cancel(); timer = nil }

    private func poll() {
        guard Self.trusted else { return }
        polls += 1
        for (bundle, label) in Self.meetingApps {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundle) {
                let nodes = Self.snapshotNodes(pid: app.processIdentifier, isBrowser: bundle.contains("Chrome") || bundle.contains("edge"))
                guard !nodes.isEmpty else { continue }
                let snap = SpeakerTagParser.parse(nodes)
                guard !snap.participants.isEmpty || !snap.active.isEmpty else { continue }
                lock.lock()
                _lastAppSeen = label
                for p in snap.participants where !_participants.contains(p) { _participants.append(p) }
                _samples.append(SpeakerSample(t: Date().timeIntervalSince(start), active: snap.active))
                lock.unlock()
                return
            }
        }
    }

    /// Flatten an app's accessibility tree (bounded) into text nodes.
    static func snapshotNodes(pid: pid_t, isBrowser: Bool) -> [AXNodeInfo] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        if isBrowser {
            // Chrome builds the web accessibility tree only when asked.
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        var nodes: [AXNodeInfo] = []
        func str(_ el: AXUIElement, _ attr: String) -> String? {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let s = v as? String else { return nil }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        func walk(_ el: AXUIElement, parent: Int?, depth: Int) {
            guard nodes.count < 4000, depth < 22 else { return }
            let texts = ["AXTitle", "AXDescription", "AXValue", "AXHelp", "AXLabel"].compactMap { str(el, $0) }
            let idx = nodes.count
            nodes.append(AXNodeInfo(texts: texts, parent: parent))
            var kids: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, "AXChildren" as CFString, &kids) == .success, let arr = kids as? [AXUIElement] {
                for k in arr { walk(k, parent: idx, depth: depth + 1) }
            }
        }
        var wins: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, "AXWindows" as CFString, &wins) == .success, let arr = wins as? [AXUIElement] {
            for w in arr {
                // Browser: only windows that are a meeting.
                if isBrowser {
                    let title = (str(w, "AXTitle") ?? "").lowercased()
                    guard title.contains("meet") || title.contains("teams") else { continue }
                }
                walk(w, parent: nil, depth: 0)
            }
        }
        return nodes
    }
}
