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

    /// Where setup-diarization.sh installs the private venv and models.
    static var diarizationDir: URL {
        Database.storageDirectory().appendingPathComponent("diarization", isDirectory: true)
    }

    static var modelDir: URL {
        diarizationDir.appendingPathComponent("models", isDirectory: true)
    }

    /// Python to run the helper with: CedarNotes' private venv when set up,
    /// else the system Python (which then needs a user-level sherpa-onnx).
    static func pythonURL() -> URL? {
        let venv = diarizationDir.appendingPathComponent("venv/bin/python3")
        if FileManager.default.fileExists(atPath: venv.path) { return venv }
        let system = URL(fileURLWithPath: "/usr/bin/python3")
        return FileManager.default.fileExists(atPath: system.path) ? system : nil
    }

    static func isReady() -> Bool {
        helperURL() != nil
            && pythonURL() != nil
            && FileManager.default.fileExists(atPath: modelDir.appendingPathComponent("segmentation.onnx").path)
            && FileManager.default.fileExists(atPath: modelDir.appendingPathComponent("embedding.onnx").path)
    }

    /// Local, per-recording windows. No voiceprint path is supplied, so no
    /// reference voice data is written or matched to prior calls.
    static func phoneWindows(at audio: URL) async throws -> PhoneSpeakerPolicy.ModelOutput {
        try await Task.detached(priority: .utility) {
            guard let helper = helperURL(), let python = pythonURL() else { throw SplitError.helperMissing }
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("cedarnotes-speaker-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: work) }
            let out = work.appendingPathComponent("windows.json")
            let p = Process()
            p.executableURL = python
            p.arguments = [helper.path, audio.path, out.path, "--phone"]
            p.standardError = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            var env = ProcessInfo.processInfo.environment
            env["CEDARNOTES_MODEL_DIR"] = modelDir.path
            p.environment = env
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw SplitError.pythonFailed("The local speaker model did not finish.") }
            return try JSONDecoder().decode(PhoneSpeakerPolicy.ModelOutput.self, from: Data(contentsOf: out))
        }.value
    }

    /// Run diarization for a finished meeting. Returns the distinct speaker labels applied.
    static func split(meetingId: Int64, audioURL: URL) async throws -> [String] {
        guard let helper = helperURL() else { throw SplitError.helperMissing }
        guard FileManager.default.fileExists(atPath: audioURL.path) else { throw SplitError.noAudio }

        let outURL = Database.audioDirectory().appendingPathComponent("meeting-\(meetingId)-diarization.json")
        defer { try? FileManager.default.removeItem(at: outURL) }

        guard let python = pythonURL() else { throw SplitError.helperMissing }
        let process = Process()
        process.executableURL = python
        let voiceURL = Database.audioDirectory().appendingPathComponent("meeting-\(meetingId)-voiceprints.json")
        defer { try? FileManager.default.removeItem(at: voiceURL) }
        process.arguments = [helper.path, audioURL.path, outURL.path, voiceURL.path]
        var env = ProcessInfo.processInfo.environment
        env["CEDARNOTES_MODEL_DIR"] = modelDir.path
        process.environment = env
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
        VoiceMemory.afterSplit(meetingId: meetingId, voiceprintsURL: voiceURL)
        return Set(Database.shared.segments(meetingId: meetingId).map { $0.channel }).intersection(applied).union(applied).sorted()
    }

    private static func bestWindow(for t: TimeInterval, in windows: [Window]) -> Window? {
        if let containing = windows.first(where: { t >= $0.start && t <= $0.end }) {
            return containing
        }
        // Otherwise nearest window by midpoint distance (transcript timestamps lag speech onset).
        return windows.min(by: { abs(($0.start + $0.end) / 2 - t) < abs(($1.start + $1.end) / 2 - t) })
    }

    /// Runs the bundled setup script (private venv + two free models).
    static func runSetup() async -> (ok: Bool, message: String) {
        guard let script = Bundle.main.resourceURL?.appendingPathComponent("setup-diarization.sh"),
              FileManager.default.fileExists(atPath: script.path) else {
            return (false, "setup script missing from the app")
        }
        return await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/bash")
                p.arguments = [script.path]
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                do { try p.run() } catch { cont.resume(returning: (false, error.localizedDescription)); return }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let tail = (String(data: data, encoding: .utf8) ?? "").split(separator: "\n").suffix(2).joined(separator: " ")
                if p.terminationStatus == 0 && isReady() { cont.resume(returning: (true, "")) }
                else { cont.resume(returning: (false, tail.isEmpty ? "setup exited with \(p.terminationStatus)" : tail)) }
            }
        }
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
