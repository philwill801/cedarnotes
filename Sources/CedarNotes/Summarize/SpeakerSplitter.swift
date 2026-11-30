import Foundation

/// Post-meeting "who said what": runs the bundled sherpa-onnx helper on the recorded
/// call audio and relabels "Others" transcript segments as Speaker 1, Speaker 2, ...
final class SpeakerSplitter {
    struct Window {
        let start: TimeInterval
        let end: TimeInterval
        let speaker: Int
    }

    enum SplitError: Error {
        case helperMissing
        case pythonFailed(String)
        case noAudio
    }

    static func isReady() -> Bool {
        helperURL() != nil
    }

    /// Run diarization for a finished meeting. Returns the distinct speaker labels applied.
    static func split(meetingId: Int64, audioURL: URL) async throws -> [String] {
        guard let helper = helperURL() else { throw SplitError.helperMissing }
        guard FileManager.default.fileExists(atPath: audioURL.path) else { throw SplitError.noAudio }

        let outURL = Database.audioDirectory().appendingPathComponent("meeting-\(meetingId)-diarization.json")
        defer { try? FileManager.default.removeItem(at: outURL) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [helper.path, audioURL.path, outURL.path]
        let errPipe = Pipe()
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "unknown error"
            throw SplitError.pythonFailed(err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let data = try? Data(contentsOf: outURL),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw SplitError.pythonFailed("Could not read diarization output")
        }
        let windows = raw.compactMap { item -> Window? in
            guard let start = item["start"] as? TimeInterval,
                  let end = item["end"] as? TimeInterval,
                  let speaker = item["speaker"] as? Int else { return nil }
            return Window(start: start, end: end, speaker: speaker)
        }
        guard !windows.isEmpty else { return [] }

        // Relabel each "Others" segment by the diarization window that contains its timestamp.
        let segments = Database.shared.segments(meetingId: meetingId)
        var applied: Set<String> = []
        for segment in segments where segment.channel == ChannelTranscriber.Channel.others.rawValue {
            guard let window = bestWindow(for: segment.t, in: windows) else { continue }
            let label = "Speaker \(window.speaker + 1)"
            Database.shared.updateSegmentLabel(id: segment.id, to: label)
            applied.insert(label)
        }
        return applied.sorted()
    }

    private static func bestWindow(for t: TimeInterval, in windows: [Window]) -> Window? {
        if let containing = windows.first(where: { t >= $0.start && t <= $0.end }) {
            return containing
        }
        // Otherwise nearest window by midpoint distance (transcript timestamps lag speech onset).
        return windows.min(by: { abs(($0.start + $0.end) / 2 - t) < abs(($1.start + $1.end) / 2 - t) })
    }

    private static func helperURL() -> URL? {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("diarize.py"),
           FileManager.default.fileExists(atPath: bundled.path) {
            return bundled
        }
        // Development fallback: running from the SwiftPM build tree.
        let dev = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Summarize
            .deletingLastPathComponent() // CedarNotes
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // project root
            .appendingPathComponent("Resources/diarize.py")
        return FileManager.default.fileExists(atPath: dev.path) ? dev : nil
    }
}
