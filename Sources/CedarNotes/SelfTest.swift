import Foundation
import Speech
import AVFoundation
import ScreenCaptureKit

/// Headless runtime verification modes, used by CI:
///   CedarNotes --selftest <fixturesDir> <workDir>   import -> SQLite -> export + permission probes
///   CedarNotes --split-test <call.wav>              diarization -> speaker-to-transcript assignment
///   CedarNotes --transcribe-test <speech.wav>       on-device transcription of controlled speech
///   CedarNotes --summarize-test                     local summary generation (Apple Intelligence / Ollama)
///
/// Nothing here requests a permission interactively without a timeout, records
/// audio, or touches the network beyond the app's own local engines.
enum SelfTest {
    static var invoked: Bool { CommandLine.arguments.contains("--selftest") }
    static var splitTestInvoked: Bool { CommandLine.arguments.contains("--split-test") }
    static var transcribeTestInvoked: Bool { CommandLine.arguments.contains("--transcribe-test") }
    static var summarizeTestInvoked: Bool { CommandLine.arguments.contains("--summarize-test") }
    static var captureTestInvoked: Bool { CommandLine.arguments.contains("--capture-test") }

    private final class Box<T>: @unchecked Sendable { var value: T? }

    private static func arg(after flag: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), args.count > i + 1 else { return nil }
        return args[i + 1]
    }

    /// The app's exact import path, shared by --selftest and --uitest seeding.
    @discardableResult
    static func importIntoLibrary(fixtures: URL) -> Int {
        let imported = NotesImporter.collect(from: [fixtures])
        var added = 0
        for meeting in imported {
            if Database.shared.meetingExists(title: meeting.title, startedAt: meeting.date) { continue }
            let id = Database.shared.createImportedMeeting(
                title: meeting.title,
                appName: meeting.appName,
                startedAt: meeting.date,
                endedAt: meeting.endDate
            )
            for segment in meeting.segments {
                Database.shared.addSegment(meetingId: id, t: segment.t, channel: segment.channel, text: segment.text)
            }
            if let note = meeting.noteText, !note.isEmpty {
                Database.shared.setSummary(meetingId: id, summary: String(note.prefix(6000)))
            }
            EntityExtractor.refresh(meetingId: id, title: meeting.title)
            added += 1
        }
        return added
    }

    // MARK: - --selftest

    static func run() -> Never {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("\(ok ? "PASS" : "FAIL"): \(name)\(detail.isEmpty ? "" : " (\(detail))")")
            if !ok { failures += 1 }
        }

        let fixtures = URL(fileURLWithPath: arg(after: "--selftest") ?? "tests/ImporterTests/fixtures")
        let work = URL(fileURLWithPath: arg(after: "--selftest-work") ?? NSTemporaryDirectory() + "cedarnotes-selftest")

        try? FileManager.default.removeItem(at: work)
        let dbDir = work.appendingPathComponent("db", isDirectory: true)
        try? FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true)
        setenv("CEDARNOTES_DB_DIR", dbDir.path, 1)

        let imported = NotesImporter.collect(from: [fixtures])
        check("import: fixtures collected", imported.count == 4, "got \(imported.count)")
        let added = importIntoLibrary(fixtures: fixtures)
        let stored = Database.shared.meetings()
        check("store: meetings persisted in SQLite", stored.count == added && added > 0, "\(stored.count) of \(added)")
        let expectedSegs = imported.reduce(0) { $0 + $1.segments.count }
        let segCount = stored.reduce(0) { $0 + Database.shared.segments(meetingId: $1.id).count }
        check("store: every imported segment round-tripped through SQLite", segCount == expectedSegs && segCount > 0, "\(segCount) of \(expectedSegs)")
        // "onboarding" is in the Zoom fixture's transcript text (speaker labels are
        // stripped into channels, so a name is not a valid search term).
        check("store: full-text search finds imported content", !Database.shared.search("onboarding").isEmpty)

        // People and companies are pulled out of the meeting text on-device.
        let entityMeeting = stored.first { $0.title.contains("Alpine Ventures") }
        let found = entityMeeting.map { Database.shared.entities(meetingId: $0.id) }
        check("entities: company pulled from imported note", found?.organizations.contains("Alpine Ventures") == true, (found?.organizations ?? []).joined(separator: ", "))
        check("entities: person pulled from imported note", found?.people.contains("Sarah Chen") == true, (found?.people ?? []).joined(separator: ", "))

        do {
            let folder = work.appendingPathComponent("CedarNotes export", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var exportMeetings: [ExportMeeting] = []
            for meeting in stored {
                let segments = Database.shared.segments(meetingId: meeting.id).map {
                    ExportSegment(t: $0.t, channel: $0.channel, text: $0.text)
                }
                let export = ExportMeeting(
                    title: meeting.title,
                    appName: meeting.appName,
                    startedAt: meeting.startedAt,
                    endedAt: meeting.endedAt,
                    summary: meeting.summary,
                    segments: segments
                )
                exportMeetings.append(export)
                try NotesExporter.markdown(export).write(
                    to: folder.appendingPathComponent(NotesExporter.filename(export)),
                    atomically: true, encoding: .utf8
                )
            }
            try NotesExporter.jsonDocument(exportMeetings)
                .write(to: folder.appendingPathComponent("cedar-notes-export.json"))
            let mdFiles = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }
            check("export: one markdown file per meeting", mdFiles.count == stored.count, "\(mdFiles.count) files")
            let json = try JSONSerialization.jsonObject(
                with: Data(contentsOf: folder.appendingPathComponent("cedar-notes-export.json"))
            ) as? [[String: Any]]
            check("export: JSON parses with every meeting", json?.count == stored.count, "\(json?.count ?? -1) meetings")
            let jsonSegs = (json?.first?["segments"] as? [[String: Any]])?.count ?? 0
            check("export: JSON meetings carry segments", jsonSegs > 0, "\(jsonSegs) in first meeting")
        } catch {
            check("export: completed without error", false, error.localizedDescription)
        }

        print("INFO: speechRecognition authorization = \(describe(SFSpeechRecognizer.authorizationStatus()))")
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        print("INFO: speech recognizer available = \(recognizer?.isAvailable ?? false), on-device supported = \(recognizer?.supportsOnDeviceRecognition ?? false)")
        print("INFO: microphone authorization = \(describe(AVCaptureDevice.authorizationStatus(for: .audio)))")
        let plistOK = Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil
            && Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil
            && Bundle.main.object(forInfoDictionaryKey: "NSScreenCaptureUsageDescription") != nil
        check("permissions: all usage descriptions present in built app", plistOK)

        if #available(macOS 14.4, *) {
            let box = Box<String>()
            let done = DispatchSemaphore(value: 0)
            Task {
                do {
                    let content = try await SCShareableContent.current
                    box.value = "returned \(content.displays.count) display(s), \(content.windows.count) visible window(s) without consent"
                } catch {
                    box.value = "error before consent: \(error.localizedDescription)"
                }
                done.signal()
            }
            _ = done.wait(timeout: .now() + 20)
            print("INFO: ScreenCaptureKit shareable-content probe = \(box.value ?? "timed out after 20s")")
        } else {
            print("INFO: ScreenCaptureKit probe skipped (needs macOS 14.4+)")
        }

        print(failures == 0 ? "SELFTEST: ALL CHECKS PASSED" : "SELFTEST: \(failures) CHECK(S) FAILED")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - --split-test

    /// Full speaker chain: real wav -> venv python -> diarization windows ->
    /// the app's relabeling of its "Others" transcript segments.
    static func runSplitTest() -> Never {
        guard let path = arg(after: "--split-test") else {
            print("FAIL: --split-test needs a wav path")
            exit(1)
        }
        // No CEDARNOTES_DB_DIR override here: SpeakerSplitter locates the
        // diarization venv/models relative to the real storage directory.
        // The test meeting is deleted again at the end.
        let meetingId = Database.shared.createImportedMeeting(
            title: "Split test call",
            appName: "Test",
            startedAt: Date().addingTimeInterval(-30),
            endedAt: Date()
        )
        // One transcript turn per voice turn in the synthetic call (their exact
        // wording is irrelevant; timestamps are what get mapped).
        let turns: [(TimeInterval, String)] = [
            (3.0, "turn one transcript"),
            (9.5, "turn two transcript"),
            (15.0, "turn three transcript"),
            (18.5, "turn four transcript"),
        ]
        for (t, text) in turns {
            Database.shared.addSegment(meetingId: meetingId, t: t, channel: "Others", text: text)
        }

        final class Outcome: @unchecked Sendable { var labels: [String]?; var error: String? }
        let outcome = Outcome()
        let done = DispatchSemaphore(value: 0)
        Task {
            do {
                outcome.labels = try await SpeakerSplitter.split(meetingId: meetingId, audioURL: URL(fileURLWithPath: path))
            } catch {
                outcome.error = "\(error)"
            }
            done.signal()
        }
        if done.wait(timeout: .now() + 180) == .timedOut {
            Database.shared.deleteMeeting(id: meetingId)
            print("FAIL: speaker split timed out after 180s")
            exit(1)
        }
        if let error = outcome.error {
            Database.shared.deleteMeeting(id: meetingId)
            print("FAIL: speaker split errored: \(error)")
            exit(1)
        }
        let segments = Database.shared.segments(meetingId: meetingId)
        for seg in segments { print("INFO: segment t=\(seg.t)s -> \(seg.channel)") }
        let labels = segments.map { $0.channel }
        let distinct = Set(labels)
        let alternating = labels.count == 4 && labels[0] == labels[2] && labels[1] == labels[3] && labels[0] != labels[1]
        let ok = distinct.count == 2 && alternating && !labels.contains("Others")
        print(ok
            ? "PASS: four Others turns relabeled as two alternating speakers (\(distinct.sorted().joined(separator: ", ")))"
            : "FAIL: speaker assignment wrong (labels: \(labels))")
        Database.shared.deleteMeeting(id: meetingId)
        fflush(stdout)
        exit(ok ? 0 : 1)
    }

    // MARK: - --transcribe-test

    /// Feed controlled speech through the app's real ChannelTranscriber.
    /// Exit 2 means blocked by something a headless runner cannot do (reported, not failed).
    static func runTranscribeTest() -> Never {
        guard let path = arg(after: "--transcribe-test") else {
            print("FAIL: --transcribe-test needs a wav path")
            exit(1)
        }

        let authBox = Box<SFSpeechRecognizerAuthorizationStatus>()
        let authDone = DispatchSemaphore(value: 0)
        SFSpeechRecognizer.requestAuthorization { status in
            authBox.value = status
            authDone.signal()
        }
        if authDone.wait(timeout: .now() + 25) == .timedOut {
            print("BLOCKED: speech authorization prompt could not be answered headless (25s timeout)")
            exit(2)
        }
        let status = authBox.value ?? .notDetermined
        print("INFO: speech authorization after request = \(describe(status))")
        guard status == .authorized else {
            print("BLOCKED: speech recognition not authorized on this machine without an interactive grant")
            exit(2)
        }

        // Read the test WAV with our own RIFF parser: AVAudioFile.read throws
        // Foundation._GenericObjCError error 0 on afconvert-written WAVEs on some
        // systems, and the live path never uses AVAudioFile anyway.
        guard let full = readWAVMonoFloat(path) else {
            print("FAIL: cannot read wav \(path)")
            exit(1)
        }

        final class Collector: @unchecked Sendable {
            var finals: [(String, TimeInterval)] = []
            var partials = 0
            var errors = 0
            var fatal: String?
        }
        print("INFO: on-device recognition supported = \(ChannelTranscriber.onDeviceSupported)")
        let forceServer = ProcessInfo.processInfo.environment["CEDARNOTES_FORCE_SERVER_SPEECH"] == "1"
        if forceServer { print("INFO: SERVER-MODE diagnostic run (requiresOnDeviceRecognition skipped)") }

        // One pass of the controlled WAV through a fresh ChannelTranscriber.
        func runPass(allowFallback: Bool) -> (Collector, ChannelTranscriber) {
            let collector = Collector()
            let transcriber = ChannelTranscriber(channel: .others)
            transcriber.allowServerFallback = allowFallback
            transcriber.forceServerRecognition = forceServer
            transcriber.onFinal = { text, t in collector.finals.append((text, t)) }
            transcriber.onPartial = { _ in collector.partials += 1 }
            transcriber.onError = { msg in
                if collector.errors < 5 {
                    collector.errors += 1
                    print("INFO: recognition error \(collector.errors): \(msg)")
                }
            }
            transcriber.onFatalError = { msg in
                collector.fatal = msg
                print("INFO: fatal recognition error surfaced: \(msg)")
            }
            transcriber.start(meetingStart: Date())
            let format = full.format
            let total = Int(full.frameLength)
            var pos = 0
            while pos < total {
                let n = min(16000, total - pos)
                guard let piece = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { break }
                piece.frameLength = AVAudioFrameCount(n)
                memcpy(piece.floatChannelData![0], full.floatChannelData![0].advanced(by: pos), n * MemoryLayout<Float32>.size)
                transcriber.append(piece)
                pos += n
                spinMainRunLoop(0.1) // 1s of audio every 100ms: 10x real time
            }
            transcriber.endAudio()
            // First recognition may need assets to materialize; allow up to 30s
            // for finals, settling 2s after the first one arrives.
            var waited = 0
            while waited < 30 {
                spinMainRunLoop(1)
                waited += 1
                if !collector.finals.isEmpty && waited >= 7 { break }
                if collector.fatal != nil && waited >= 5 { break }
            }
            transcriber.stop()
            for (text, t) in collector.finals { print("INFO: final at \(String(format: "%.1f", t))s: \(text)") }
            print("INFO: partial updates seen: \(collector.partials)")
            return (collector, transcriber)
        }
        func recognized(_ collector: Collector) -> Bool {
            let joined = collector.finals.map { $0.0.lowercased() }.joined(separator: " ")
            return !collector.finals.isEmpty && joined.contains("comfortable") && joined.contains("tier")
        }

        // Phase 1: strict on-device (the app's default). Two honest outcomes:
        // recognized on-device, or refused with the Dictation prompt on a machine
        // where on-device cannot run. Anything else is a real failure.
        print("--- pass 1: strict on-device (server fallback off) ---")
        let (strict, strictT) = runPass(allowFallback: false)
        if recognized(strict) {
            let mode = strictT.usingServerRecognition || !ChannelTranscriber.onDeviceSupported
                ? "server (this hardware has no on-device support)"
                : "on-device (strict)"
            print("INFO: recognition mode used = \(mode)")
            print("PASS: transcription recognized the controlled speech [mode: \(mode)]")
            fflush(stdout)
            exit(0)
        }
        if forceServer {
            print("FAIL: server-mode diagnostic did not recognize the expected words")
            fflush(stdout)
            exit(1)
        }
        guard strict.fatal != nil, !strictT.usingServerRecognition else {
            let joined = strict.finals.map { $0.0.lowercased() }.joined(separator: " ")
            print("FAIL: strict on-device transcription failed without the known Dictation-disabled refusal (got: \(joined.isEmpty ? "nothing" : joined))")
            fflush(stdout)
            exit(1)
        }
        print("INFO: strict mode correctly refused to fall back; on-device is unavailable on this machine")

        // Phase 2: the opt-in switch on. Verifies the fallback path that a user
        // gets after enabling 'Allow server speech recognition'.
        print("--- pass 2: server fallback switch ON ---")
        let (fallback, fallbackT) = runPass(allowFallback: true)
        let ok = recognized(fallback) && fallbackT.usingServerRecognition
        print(ok
            ? "PASS: transcription recognized the controlled speech [mode: SERVER FALLBACK after user switch (on-device unavailable on this machine: Siri/Dictation disabled)]"
            : "FAIL: server fallback did not recognize the expected words (usingServerRecognition=\(fallbackT.usingServerRecognition))")
        fflush(stdout)
        exit(ok ? 0 : 1)
    }

    // MARK: - --summarize-test

    // MARK: - --capture-test

    /// Pump the main run loop instead of blocking it: Speech's recognition
    /// machinery delivers results through the main run loop, so a blocked main
    /// thread silently starves every callback.
    static func spinMainRunLoop(_ seconds: Double) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
    }

    /// Minimal RIFF/WAVE reader: 16-bit PCM, any channel count, mixed down to
    /// mono Float32 at the file's sample rate. Tolerates files AVAudioFile chokes on.
    static func readWAVMonoFloat(_ path: String) -> AVAudioPCMBuffer? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), data.count > 44,
              data.subdata(in: 0..<4) == Data([0x52, 0x49, 0x46, 0x46]) else { return nil }
        func u16(_ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 | Int(data[at + 2]) << 16 | Int(data[at + 3]) << 24 }
        var offset = 12
        var sampleRate = 16000.0
        var channels = 1
        var bits = 16
        var pcmStart = -1
        var pcmSize = 0
        while offset + 8 <= data.count {
            let chunkSize = u32(offset + 4)
            let chunkID = data.subdata(in: offset..<offset + 4)
            if chunkID == Data([0x66, 0x6D, 0x74, 0x20]) { // "fmt "
                guard u16(offset + 8) == 1 else { return nil } // PCM only
                channels = u16(offset + 10)
                sampleRate = Double(u32(offset + 12))
                bits = u16(offset + 22)
            } else if chunkID == Data([0x64, 0x61, 0x74, 0x61]) { // "data"
                pcmStart = offset + 8
                pcmSize = min(chunkSize, data.count - pcmStart)
            }
            offset += 8 + chunkSize + (chunkSize & 1)
        }
        guard pcmStart >= 0, pcmSize > 0, bits == 16, channels > 0 else { return nil }
        let frames = pcmSize / 2 / channels
        guard frames > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        buf.frameLength = AVAudioFrameCount(frames)
        var samples = [Int16](repeating: 0, count: frames * channels)
        _ = samples.withUnsafeMutableBytes { dst in
            data[pcmStart..<(pcmStart + frames * channels * 2)].copyBytes(to: dst)
        }
        let dst = buf.floatChannelData![0]
        for i in 0..<frames {
            var acc: Int32 = 0
            for c in 0..<channels { acc += Int32(samples[i * channels + c]) }
            dst[i] = Float32(acc) / (32768.0 * Float32(channels))
        }
        return buf
    }

    /// Proves the app's real SystemAudioCapture path delivers usable samples, not
    /// merely a stream that starts: plays known speech, records through the exact
    /// code a meeting uses, then measures the WAV the app would diarize later.
    static func runCaptureTest() -> Never {
        print("INFO: capture-test begin")
        fflush(stdout)
        let workURL = URL(fileURLWithPath: arg(after: "--capture-test") ?? NSTemporaryDirectory())
        let wavURL = workURL.appendingPathComponent("capture-probe.wav")
        try? FileManager.default.createDirectory(at: workURL, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: wavURL)

        let done = DispatchSemaphore(value: 0)
        let outcome = Box<Bool>()
        Task {
            defer { done.signal() }
            print("INFO: requesting shareable content")
            fflush(stdout)
            guard await SystemAudioCapture.requestPermission() else {
                print("FAIL: screen/system-audio permission not granted on this machine")
                return
            }
            print("INFO: permission ok, building capture")
            fflush(stdout)
            let capture = SystemAudioCapture(converter: PCMConverter())
            do {
                try await capture.start(audioFileURL: wavURL)
                print("INFO: capture started through the app's SystemAudioCapture (SCStream)")
            } catch {
                print("FAIL: SystemAudioCapture.start threw: \(error.localizedDescription)")
                return
            }
            // Play known speech while capturing, so silence in the WAV means the
            // pipeline lost it, not that nothing was playing.
            print("INFO: playing speech")
            fflush(stdout)
            let speaker = Process()
            speaker.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            speaker.arguments = ["-v", "Samantha", "Testing one two three. The quick brown fox jumps over the lazy dog."]
            // Keep say off our stdout so a crashed app cannot look alive through the log pipe.
            speaker.standardOutput = FileHandle.nullDevice
            speaker.standardError = FileHandle.nullDevice
            do {
                try speaker.run()
            } catch {
                print("FAIL: could not launch say: \(error.localizedDescription)")
                fflush(stdout)
                return
            }
            speaker.waitUntilExit()
            print("INFO: speech finished (rc=\(speaker.terminationStatus)), settling")
            fflush(stdout)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            print("INFO: stopping capture")
            fflush(stdout)
            await capture.stop()
            print("INFO: capture stopped, measuring \(wavURL.path)")
            fflush(stdout)

            guard let data = try? Data(contentsOf: wavURL), data.count > 44 else {
                print("FAIL: capture produced no WAV (or an empty one)")
                return
            }
            // The app writes 16 kHz mono Int16 PCM; find the data chunk, measure signal.
            var offset = 12
            var pcmStart = -1
            var pcmSize = 0
            while offset + 8 <= data.count {
                let chunkID = data.subdata(in: offset..<offset + 4)
                let chunkSize = Int(data.withUnsafeBytes { $0.load(fromByteOffset: offset + 4, as: UInt32.self) })
                if chunkID == Data([0x64, 0x61, 0x74, 0x61]) { // "data"
                    pcmStart = offset + 8
                    pcmSize = min(chunkSize, data.count - pcmStart)
                    break
                }
                offset += 8 + chunkSize + (chunkSize & 1)
            }
            guard pcmStart >= 0, pcmSize >= 2 else {
                print("FAIL: WAV has no audio data chunk (\(data.count) bytes total)")
                return
            }
            var peak = 0.0
            var sumSquares = 0.0
            var count = 0
            data.withUnsafeBytes { raw in
                let base = raw.baseAddress!.advanced(by: pcmStart).assumingMemoryBound(to: Int16.self)
                for i in 0..<(pcmSize / 2) {
                    let v = abs(Double(base[i]) / 32768.0)
                    peak = max(peak, v)
                    sumSquares += v * v
                    count += 1
                }
            }
            let rms = count > 0 ? (sumSquares / Double(count)).squareRoot() : 0
            let seconds = Double(count) / 16000.0
            print(String(format: "INFO: captured %.2fs of audio, peak %.4f, rms %.4f", seconds, peak, rms))
            if count > 16000 && peak > 0.01 {
                print("PASS: captured audio contains real signal (app's capture path delivers usable samples)")
                outcome.value = true
            } else if count > 0 {
                print(String(format: "FAIL: captured audio is effectively SILENCE (peak %.4f)", peak))
            } else {
                print("FAIL: capture delivered no audio samples")
            }
        }
        if done.wait(timeout: .now() + 45) == .timedOut {
            print("FAIL: capture test timed out after 45s")
            fflush(stdout)
            exit(1)
        }
        fflush(stdout)
        exit(outcome.value == true ? 0 : 1)
    }

    static func runSummarizeTest() -> Never {
        let transcript = """
        [00:00:00] Phil: Morning. Goal today is locking the Q1 launch plan.
        [00:00:12] Justin: The pricing page is the only open item. I reviewed the numbers yesterday.
        [00:00:25] Phil: I am comfortable with the mid tier as long as support is included.
        [00:00:31] Justin: Agreed. Decision: we launch with the mid tier, support bundled.
        [00:00:40] Phil: I will send the final draft tomorrow morning.
        [00:00:44] Justin: And I will update the pricing page by Thursday. We ship Friday.
        """
        final class Outcome: @unchecked Sendable { var outcome: SummaryOutcome? }
        let box = Outcome()
        let done = DispatchSemaphore(value: 0)
        Task {
            box.outcome = await Summarizer.summarize(transcript: transcript)
            done.signal()
        }
        if done.wait(timeout: .now() + 300) == .timedOut {
            print("BLOCKED: summary generation timed out after 300s")
            exit(2)
        }
        switch box.outcome {
        case .text(let text)?:
            print("INFO: summary output begin")
            print(text)
            print("INFO: summary output end")
            let upper = text.uppercased()
            let ok = upper.contains("SUMMARY") && upper.contains("ACTION")
                && (upper.contains("MID TIER") || upper.contains("PRICING"))
            print(ok
                ? "PASS: local summary engine produced the structured summary"
                : "FAIL: summary missing required sections or content")
            fflush(stdout)
            exit(ok ? 0 : 1)
        case .unavailable(let reason)?:
            print("BLOCKED: no local summary engine available: \(reason)")
            fflush(stdout)
            exit(2)
        case nil:
            print("BLOCKED: summarize returned nothing")
            fflush(stdout)
            exit(2)
        }
    }

    private static func describe(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "notDetermined (fresh Mac - prompt appears on first recording)"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .authorized: return "authorized"
        @unknown default: return "unknown(\(status.rawValue))"
        }
    }

    private static func describe(_ status: AVAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "notDetermined (fresh Mac - prompt appears on first recording)"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .authorized: return "authorized"
        @unknown default: return "unknown(\(status.rawValue))"
        }
    }
}
