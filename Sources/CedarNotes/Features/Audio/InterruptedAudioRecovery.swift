import Foundation

/// Inspect interrupted standard recordings without writing, renaming or deleting any audio.
/// Count verified audio separately from gaps; even a clean scan cannot prove the last buffered part survived.
enum InterruptedAudioRecovery {
    struct Scan {
        var verifiedFrames = 0
        var unreadableParts = 0
        var hasSequenceGap = false

        var notice: String {
            if unreadableParts > 0 || hasSequenceGap {
                return "Recording interrupted. Some saved system-audio parts are missing or couldn't be verified. Available files were kept."
            }
            if verifiedFrames > 0 {
                return "Recovered encrypted system audio. The last unfinished part may be missing."
            }
            return "Recording interrupted before saved system audio could be verified."
        }
    }

    static func inspect(_ names: [String], meetingID: Int64, framesAt: (Int) -> Int?) -> Scan {
        let base = "meeting-\(meetingID)"
        var groups: [String: Set<Int>] = [:]
        var scan = Scan()
        for (i, name) in names.enumerated() {
            if let part = locate(name, base: base) {
                if !groups[part.stem, default: []].insert(part.index).inserted {
                    scan.hasSequenceGap = true
                }
            } else {
                scan.hasSequenceGap = true
            }
            if let frames = framesAt(i), frames > 0 {
                let (next, overflow) = scan.verifiedFrames.addingReportingOverflow(frames)
                if overflow { scan.unreadableParts += 1 } else { scan.verifiedFrames = next }
            } else {
                scan.unreadableParts += 1
            }
        }
        for indices in groups.values {
            // Distinct nonnegative indices are contiguous from 0 iff max is count - 1.
            if indices.max() != indices.count - 1 { scan.hasSequenceGap = true }
        }
        return scan
    }

    private static func locate(_ name: String, base: String) -> (stem: String, index: Int)? {
        guard name.hasSuffix(".wav") else { return nil }
        let fields = String(name.dropLast(4)).components(separatedBy: "-partphone-")
        guard fields.count <= 2, let stem = fields.first else { return nil }
        if stem != base {
            let resumePrefix = base + "-part"
            guard stem.hasPrefix(resumePrefix) else { return nil }
            let stamp = stem.dropFirst(resumePrefix.count)
            guard !stamp.isEmpty, stamp.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        }
        if fields.count == 1 { return (stem, 0) }
        let part = fields[1]
        guard part.count == 8, part.utf8.allSatisfy({ (48...57).contains($0) }), let index = Int(part), index > 0 else { return nil }
        return (stem, index)
    }

    static func tests() -> [(String, Bool)] {
        let base = "meeting-7"
        let root = base + ".wav"
        let p1 = base + "-partphone-00000001.wav"
        let p2 = base + "-partphone-00000002.wav"
        let resume = base + "-part1766000000.wav"
        let r1 = base + "-part1766000000-partphone-00000001.wav"
        let ok = inspect([root,p1,resume,r1], meetingID: 7) { _ in 16_000 }
        let corrupt = inspect([root,p1,p2], meetingID: 7) { $0 == 1 ? nil : 16_000 }
        let missing = inspect([root,p2], meetingID: 7) { _ in 16_000 }
        let missingResumeStart = inspect([root,r1], meetingID: 7) { _ in 16_000 }
        let empty = inspect([], meetingID: 7) { _ in nil }
        let malformed = inspect([root,base + "-partphone-00000000.wav"], meetingID: 7) { _ in 16_000 }
        return [
            ("interrupted audio counts verified original and resumed parts", ok.verifiedFrames == 64_000 && ok.unreadableParts == 0 && !ok.hasSequenceGap && ok.notice.contains("last unfinished part")),
            ("unreadable middle part is reported rather than silently skipped", corrupt.verifiedFrames == 32_000 && corrupt.unreadableParts == 1 && !corrupt.hasSequenceGap && corrupt.notice.contains("couldn't be verified")),
            ("inferred gap in otherwise verified base chunks is reported", missing.verifiedFrames == 32_000 && missing.unreadableParts == 0 && missing.hasSequenceGap),
            ("missing first chunk of resumed group is reported independently", missingResumeStart.hasSequenceGap),
            ("no parts doesn't report recovery success", empty.verifiedFrames == 0 && !empty.notice.hasPrefix("Recovered")),
            ("malformed zero-index suffix cannot claim a clean sequence", malformed.hasSequenceGap),
        ]
    }
}
