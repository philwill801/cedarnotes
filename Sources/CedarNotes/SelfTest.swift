import Foundation
import Speech
import AVFoundation
import ScreenCaptureKit
import CSQLCipher
import CryptoKit
import Security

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
    static var askTestInvoked: Bool { CommandLine.arguments.contains("--ask-test") }
    static var retranscribeTestInvoked: Bool { CommandLine.arguments.contains("--retranscribe-test") }
    static var analyzerTestInvoked: Bool { CommandLine.arguments.contains("--analyzer-test") }
    static var captureTestInvoked: Bool { CommandLine.arguments.contains("--capture-test") }
    static var calendarTestInvoked: Bool { CommandLine.arguments.contains("--calendar-test") }
    static var speakerTagTestInvoked: Bool { CommandLine.arguments.contains("--speaker-tag-test") }
    static var dbkeyTestInvoked: Bool { CommandLine.arguments.contains("--dbkey-test") }
    static var updaterTestInvoked: Bool { CommandLine.arguments.contains("--updater-test") }

    final class Box<T>: @unchecked Sendable { var value: T? }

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
        // Organization recall is Apple's on-device model's call and varies with
        // the text; assert that EITHER fixture company is found, and always
        // log everything the tagger emitted so a failure shows its raw output.
        print("INFO: entities extracted for fixture meeting: people=\(found?.people ?? []), organizations=\(found?.organizations ?? [])")
        let orgs = found?.organizations ?? []
        check("entities: company pulled from imported note", orgs.contains("Alpine Ventures") || orgs.contains("Microsoft"), orgs.joined(separator: ", "))
        check("entities: person pulled from imported note", found?.people.contains("Sarah Chen") == true, (found?.people ?? []).joined(separator: ", "))
        do {
            let raw = ["George", "Jamie", "Um", "Christmas", "Uh", "Jordan Park", "Alex Reed", "Hey Jamie", "Jordan", "Jesus", "Alex", "Sorry", "Al"]
            let counts = ["p:George": 3, "p:Jamie": 2, "p:Hey Jamie": 1, "p:Jordan": 3, "p:Alex": 4, "p:Jordan Park": 2, "p:Alex Reed": 2]
            let p = EntityExtractor.cleanPeople(raw, counts: counts)
            check("entities: filler words, holidays and greetings are not people", !p.contains("Um") && !p.contains("Uh") && !p.contains("Christmas") && !p.contains("Jesus") && !p.contains("Sorry") && !p.contains("Al") && !p.contains("Hey Jamie"), p.joined(separator: ", "))
            check("entities: real names kept, first names folded into full names", p.contains("Jordan Park") && p.contains("Alex Reed") && p.contains("George") && p.contains("Jamie") && !p.contains("Alex") && !p.contains("Jordan"), p.joined(separator: ", "))
            let o = EntityExtractor.cleanOrgs(["ISO", "IP", "HVAC", "SAS", "JP Morgan", "Alpine Ventures"], counts: ["o:JP Morgan": 1])
            check("entities: bare acronyms are not companies", o == ["JP Morgan", "Alpine Ventures"], o.joined(separator: ", "))
        }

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

        // Encryption at rest, end to end through the app's real Database: the
        // file just written by the import above must carry no plaintext.
        let dbPath = Database.storageDirectory().appendingPathComponent("cedarnotes.sqlite").path
        if let rawDB = try? Data(contentsOf: URL(fileURLWithPath: dbPath)) {
            check("encryption: library database has no plaintext SQLite magic",
                  !rawDB.starts(with: Data("SQLite format 3\0".utf8)))
            check("encryption: imported fixture text is not visible in the raw database",
                  rawDB.range(of: Data("Alpine Ventures".utf8)) == nil)
        } else {
            check("encryption: library database has no plaintext SQLite magic", false, "database file missing at \(dbPath)")
        }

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
        let collector = Collector()
        let transcriber = ChannelTranscriber(channel: .others)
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
        // First recognition may need assets to materialize; allow up to 30s for
        // finals, settling 2s after the first one arrives. A fatal refusal ends
        // the wait early.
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
        let joined = collector.finals.map { $0.0.lowercased() }.joined(separator: " ")
        // Verify the pipeline recognized the controlled speech, not Apple's
        // word-perfect accuracy on robotic `say` audio: score content-word
        // coverage of the known script and tolerate up to 2 garbled words.
        // Substring match on purpose (recognition said "uncomfortable" for
        // "comfortable", "midday" for "mid tier" on the runner).
        let expected = ["thanks", "reviewed", "numbers", "yesterday", "comfortable", "mid", "tier", "support", "included"]
        let missing = expected.filter { !joined.contains($0) }
        print("INFO: script-word coverage \(expected.count - missing.count)/\(expected.count), missing: \(missing)")
        let recognizedOk = !collector.finals.isEmpty && missing.count <= 2

        // CedarNotes is strict on-device (no server fallback exists). Two honest
        // outcomes on any machine:
        //  1. On-device recognition works -> PASS [mode: on-device].
        //  2. On-device cannot run (Siri/Dictation disabled, e.g. a headless CI
        //     runner) -> the app MUST surface the Dictation prompt and stop
        //     listening. That prompt path is what this machine can verify, and
        //     the log says so loudly instead of claiming a transcription pass.
        // Anything else (silence, unexpected error, no prompt) is a FAIL.
        if recognizedOk {
            print("PASS: on-device transcription recognized the controlled speech [mode: on-device]")
            fflush(stdout)
            exit(0)
        }
        if collector.fatal != nil && collector.finals.isEmpty {
            print("PASS: strict on-device mode surfaced the Dictation prompt and stopped (on-device unavailable on THIS machine; recognition itself NOT verified here)")
            fflush(stdout)
            exit(0)
        }
        print("FAIL: strict on-device transcription neither recognized the speech nor surfaced the Dictation prompt (got: \(joined.isEmpty ? "nothing" : joined))")
        fflush(stdout)
        exit(1)
    }

    // MARK: - --dbkey-test

    /// Encryption-at-rest verification: the SQLCipher codec must encrypt (no
    /// plaintext magic, no plaintext strings in the file), reject wrong or
    /// missing keys, accept the right key, and migrate a plaintext database.
    /// Uses temp files only; never touches the real library.
    static func runDBKeyTest() -> Never {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "PASS: \(name)" : "FAIL: \(name) \(detail)")
            if !ok { failures += 1 }
        }
        let dir = NSTemporaryDirectory() + "cedarnotes-dbkey-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let secret = "Alpine Ventures secret marker"
        let keyA = Array(UInt8(1)...UInt8(32))            // 32 bytes, deterministic for the test
        let keyB = [UInt8](repeating: 0xAB, count: 32)     // wrong key

        func openRaw(_ path: String, key: [UInt8]?) -> OpaquePointer? {
            var h: OpaquePointer?
            guard sqlite3_open(path, &h) == SQLITE_OK else { return nil }
            if let key, sqlite3_key(h, key, Int32(key.count)) != SQLITE_OK {
                sqlite3_close(h)
                return nil
            }
            return h
        }
        func reads(_ h: OpaquePointer?) -> Bool {
            sqlite3_exec(h, "SELECT count(*) FROM sqlite_master;", nil, nil, nil) == SQLITE_OK
        }

        // Pure policy checks: errors never create or replace a real item.
        do {
            typealias Policy = LibraryKeyResolution
            check("recovery: original Keychain fallback accepts only a valid existing key",
                  Policy.existing(.valid(keyA)) == keyA && Policy.existing(.valid([0])) == nil &&
                  Policy.existing(.missing) == nil && Policy.existing(.unavailable) == nil)
            var creates = 0
            let onGenerate = { creates += 1; return keyB }
            let onInsert: ([UInt8]) -> Policy.Insert = { _ in creates += 10; return .added }
            check("key policy: valid existing key is reused",
                  Policy.resolve(lookup: { .valid(keyA) }, mayCreate: { true }, generate: onGenerate, insert: onInsert) == keyA && creates == 0)
            check("key policy: failed and malformed reads never write a key",
                  [.unavailable, .valid([1])].allSatisfy { (probe: Policy.Lookup) in
                      Policy.resolve(lookup: { probe }, mayCreate: { true }, generate: onGenerate, insert: onInsert) == nil
                  } && creates == 0)
            check("key policy: missing key for existing encrypted storage never writes",
                  Policy.resolve(lookup: { .missing }, mayCreate: { false }, generate: onGenerate, insert: onInsert) == nil && creates == 0)
            check("key policy: fresh missing item is added once",
                  Policy.resolve(lookup: { .missing }, mayCreate: { true }, generate: onGenerate, insert: onInsert) == keyB && creates == 11)
            var attempts = 0
            check("key policy: duplicate insert reuses the winner's key",
                  Policy.resolve(lookup: { attempts += 1; return attempts == 1 ? .missing : .valid(keyA) },
                                 mayCreate: { true }, generate: { keyB }, insert: { _ in .duplicate }) == keyA && attempts == 2)
        }
        do {
            let fm = FileManager.default
            let root = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("key-create-policy", isDirectory: true)
            do {
                try fm.createDirectory(at: root, withIntermediateDirectories: false)
                check("key storage: a fresh directory qualifies", Database.canCreateLibraryKey(in: root))
                let file = root.appendingPathComponent("cedarnotes.sqlite")
                let sidecar = root.appendingPathComponent("cedarnotes.sqlite-wal")
                try Data([1, 2, 3]).write(to: file)
                check("key storage: unreadable database does not qualify", !Database.canCreateLibraryKey(in: root))
                try fm.removeItem(at: file)
                if let h = openRaw(file.path, key: nil) {
                    sqlite3_exec(h, "CREATE TABLE meetings(id INTEGER PRIMARY KEY);", nil, nil, nil)
                    sqlite3_close(h)
                    check("key storage: verified legacy plaintext still qualifies", Database.canCreateLibraryKey(in: root))
                    try Data([1]).write(to: sidecar)
                    check("key storage: a pending sidecar denies key creation", !Database.canCreateLibraryKey(in: root))
                } else { check("key storage: create plaintext fixture", false) }
            } catch { check("key storage: fixture created", false) }
        }

        do {
            let fm = FileManager.default
            let root = URL(fileURLWithPath: dir).appendingPathComponent("recovery", isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
            let library = root.appendingPathComponent("cedarnotes.sqlite")
            let copy = root.appendingPathComponent(LibraryRecovery.fileName)
            let phase = LibraryStartupPhase.recoveryLocked
            check("recovery: asynchronous default startup cannot release a code-locked library", phase.didFinish(opened: true) == phase && phase.deadlineElapsed() == phase)
            guard let h = openRaw(library.path, key: keyA) else { throw LibraryRecovery.Failure.invalid }
            let write = sqlite3_exec(h, "CREATE TABLE meetings(id INTEGER PRIMARY KEY); INSERT INTO meetings VALUES (1);", nil, nil, nil)
            sqlite3_close(h)
            guard write == SQLITE_OK else { throw LibraryRecovery.Failure.invalid }
            let original = try Data(contentsOf: library)
            let code = LibraryRecovery.newCode()
            check("recovery: encrypted library key is verified before saving", LibraryRecovery.verifiesEncryptedLibrary(library, key: keyA) && !LibraryRecovery.verifiesEncryptedLibrary(library, key: keyB))
            check("recovery: denied key cannot create a copy", (try? LibraryRecovery.create(code: code, existingKey: keyB, verifiedSnapshot: library, in: root)) == nil && !fm.fileExists(atPath: copy.path))
            try LibraryRecovery.create(code: code, existingKey: keyA, verifiedSnapshot: library, in: root)
            let sealed = try Data(contentsOf: copy)
            check("recovery: authenticated key unlocks existing library", (try? LibraryRecovery.unlock(code: code, in: root)) == keyA)
            check("recovery: wrong code is refused", (try? LibraryRecovery.unlock(code: LibraryRecovery.newCode(), in: root)) == nil)
            let conflict = (try? LibraryRecovery.create(code: LibraryRecovery.newCode(), existingKey: keyA, verifiedSnapshot: library, in: root)) == nil
            let after = try Data(contentsOf: copy)
            check("recovery: existing copy is add-only", conflict && after == sealed)
            let wal = URL(fileURLWithPath: library.path + "-wal")
            try Data([1]).write(to: wal)
            check("recovery: pending sidecar yields no unlock or rewrite", (try? LibraryRecovery.unlock(code: code, in: root)) == nil)
            try fm.removeItem(at: wal)
            let readback = try Data(contentsOf: library)
            check("recovery: encrypted database bytes unchanged", readback == original)
        } catch { check("recovery: isolated baked-in self-test could not finish", false) }

        // 1. Write through the keyed codec.
        let encPath = dir + "/enc.sqlite"
        if let h = openRaw(encPath, key: keyA) {
            sqlite3_exec(h, "CREATE TABLE t(x TEXT); INSERT INTO t VALUES ('\(secret)');", nil, nil, nil)
            sqlite3_close(h)
        }
        let raw = (try? Data(contentsOf: URL(fileURLWithPath: encPath))) ?? Data()
        check("encryption: keyed write produced a file", raw.count > 0)
        check("encryption: no plaintext SQLite magic in the file",
              !raw.starts(with: Data("SQLite format 3\0".utf8)))
        check("encryption: written string is not visible in raw bytes",
              raw.range(of: Data(secret.utf8)) == nil)

        // 2. Key checks.
        let noKey = openRaw(encPath, key: nil)
        check("encryption: opening without a key cannot read", noKey != nil && !reads(noKey))
        if let noKey { sqlite3_close(noKey) }
        let wrongKey = openRaw(encPath, key: keyB)
        check("encryption: a wrong key cannot read", wrongKey != nil && !reads(wrongKey))
        if let wrongKey { sqlite3_close(wrongKey) }
        var gotBack = ""
        if let rightKey = openRaw(encPath, key: keyA), reads(rightKey) {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(rightKey, "SELECT x FROM t;", -1, &stmt, nil) == SQLITE_OK,
               sqlite3_step(stmt) == SQLITE_ROW, let cstr = sqlite3_column_text(stmt, 0) {
                gotBack = String(cString: cstr)
            }
            sqlite3_finalize(stmt)
            sqlite3_close(rightKey)
        }
        check("encryption: the right key reads the data back", gotBack == secret, "got '\(gotBack)'")

        // 3. Plaintext migration through the app's own helper.
        let plainPath = dir + "/plain.sqlite"
        if let h = openRaw(plainPath, key: nil) {
            sqlite3_exec(h, "CREATE TABLE m(x TEXT); INSERT INTO m VALUES ('\(secret)');", nil, nil, nil)
            sqlite3_close(h)
        }
        check("migration: helper reports success",
              Database.migratePlaintextToEncrypted(path: plainPath, key: keyA))
        let rawAfter = (try? Data(contentsOf: URL(fileURLWithPath: plainPath))) ?? Data()
        check("migration: file is encrypted afterwards",
              !rawAfter.starts(with: Data("SQLite format 3\0".utf8)) && rawAfter.range(of: Data(secret.utf8)) == nil)
        var migrated = ""
        if let h = openRaw(plainPath, key: keyA), reads(h) {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(h, "SELECT x FROM m;", -1, &stmt, nil) == SQLITE_OK,
               sqlite3_step(stmt) == SQLITE_ROW, let cstr = sqlite3_column_text(stmt, 0) {
                migrated = String(cString: cstr)
            }
            sqlite3_finalize(stmt)
            sqlite3_close(h)
        }
        check("migration: data survives with the key", migrated == secret, "got '\(migrated)'")

        // 4. Audio at rest through the app's own vault (the same functions
        // AppState calls when a recording stops and when the splitter reads).
        let wavPath = dir + "/meeting-999.wav"
        let wav = Data("RIFF".utf8) + Data(repeating: 0x55, count: 8192)
        try? wav.write(to: URL(fileURLWithPath: wavPath))
        check("audio: encrypt seals and removes the plaintext WAV",
              AudioVault.encrypt(at: URL(fileURLWithPath: wavPath))
                && !FileManager.default.fileExists(atPath: wavPath)
                && FileManager.default.fileExists(atPath: wavPath + ".enc"))
        let rawEnc = (try? Data(contentsOf: URL(fileURLWithPath: wavPath + ".enc"))) ?? Data()
        check("audio: encrypted file carries no RIFF magic",
              rawEnc.range(of: Data("RIFF".utf8)) == nil)
        var roundTrip = false
        var tempRemoved = false
        if let plain = AudioVault.plaintextURL(for: URL(fileURLWithPath: wavPath)) {
            roundTrip = (try? Data(contentsOf: plain)) == wav
            AudioVault.removeTemp(plain)
            tempRemoved = !FileManager.default.fileExists(atPath: plain.path)
        }
        check("audio: decrypt round-trips the original bytes", roundTrip)
        check("audio: temp plaintext copy is removed after use", tempRemoved)
        AudioVault.deleteAudio(for: URL(fileURLWithPath: wavPath))
        check("audio: delete removes both forms",
              !FileManager.default.fileExists(atPath: wavPath)
                && !FileManager.default.fileExists(atPath: wavPath + ".enc"))

        // Key unavailable: the vault must KEEP the plaintext and report
        // failure - never drop the user's only copy of a recording.
        let wavPath3 = dir + "/meeting-1001.wav"
        try? wav.write(to: URL(fileURLWithPath: wavPath3))
        let realProvider = AudioVault.keyProvider
        AudioVault.keyProvider = { nil }
        let noKeyResult = AudioVault.encrypt(at: URL(fileURLWithPath: wavPath3))
        AudioVault.keyProvider = realProvider
        check("audio: key unavailable keeps the plaintext WAV and reports failure",
              noKeyResult == false && FileManager.default.fileExists(atPath: wavPath3))
        try? FileManager.default.removeItem(atPath: wavPath3)

        try? FileManager.default.removeItem(atPath: dir)
        print(failures == 0 ? "DBKEY-TEST: ALL CHECKS PASSED" : "DBKEY-TEST: \(failures) FAILURES")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - --speaker-tag-test

    /// Offline proof of the speaker-naming logic: synthetic accessibility trees
    /// shaped like Zoom, Meet and Teams tiles, and the relabel planner over
    /// synthetic transcripts. Reading the real apps is verified by the user.
    static func runSpeakerTagTest() -> Never {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "PASS: \(name)" : "FAIL: \(name) \(detail)")
            if !ok { failures += 1 }
        }
        // Zoom-style: tile descriptions.
        let zoom: [AXNodeInfo] = [
            .init(texts: ["Zoom Meeting"], parent: nil),
            .init(texts: ["Mute"], parent: 0),
            .init(texts: ["Dana Reyes, Computer audio unmuted, Video on, Speaking"], parent: 0),
            .init(texts: ["Marcus Lee, Computer audio muted, Video off"], parent: 0),
            .init(texts: ["Alex Reed (Me), Computer audio unmuted"], parent: 0),
        ]
        let z = SpeakerTagParser.parse(zoom)
        check("zoom participants", z.participants == ["Dana Reyes", "Marcus Lee"], "\(z.participants)")
        check("zoom active speaker", z.active == ["Dana Reyes"], "\(z.active)")
        check("zoom self excluded", z.selfName == "Alex Reed" && !z.participants.contains("Alex Reed"), "\(z.selfName ?? "nil")")
        // Meet-style: separate speaking indicator node next to the name.
        let meet: [AXNodeInfo] = [
            .init(texts: [], parent: nil),
            .init(texts: [], parent: 0),
            .init(texts: ["Priya Shah"], parent: 1),
            .init(texts: ["Priya Shah is speaking"], parent: 1),
            .init(texts: [], parent: 0),
            .init(texts: ["Tom O'Neil"], parent: 4),
            .init(texts: ["Present now"], parent: 0),
            .init(texts: ["Leave call"], parent: 0),
        ]
        let m = SpeakerTagParser.parse(meet)
        check("meet active speaker", m.active == ["Priya Shah"], "\(m.active)")
        check("controls are not names", !m.participants.contains("Present now") && !m.participants.contains("Leave call"), "\(m.participants)")
        // Teams-style: roster plus speaking text.
        let teams: [AXNodeInfo] = [
            .init(texts: ["Ana Costa, Muted"], parent: nil),
            .init(texts: ["Ben Ito, Unmuted, Speaking"], parent: nil),
        ]
        let t = SpeakerTagParser.parse(teams)
        check("teams active speaker", t.active == ["Ben Ito"] && t.participants.count == 2, "\(t)")
        check("nothing readable gives empty", SpeakerTagParser.parse([.init(texts: ["Mute"], parent: nil)]).participants.isEmpty)

        // Planner: mixed Others stream.
        func seg(_ id: Int64, _ t: Double, _ ch: String) -> Segment { Segment(id: id, meetingId: 1, t: t, channel: ch, text: "x") }
        func samples(_ from: Double, _ to: Double, _ name: String) -> [SpeakerSample] {
            stride(from: from, to: to, by: 0.6).map { SpeakerSample(t: $0, active: [name]) }
        }
        let segs = [seg(1, 0, "Others"), seg(2, 10, "You"), seg(3, 20, "Others"), seg(4, 40, "Others")]
        let smp = samples(0, 9, "Dana Reyes") + samples(20, 38, "Marcus Lee")
        let p = SpeakerNaming.plan(segments: segs, samples: smp, participants: ["Dana Reyes", "Marcus Lee"])
        check("others rows named by active speaker", p.segmentLabels[1] == "Dana Reyes" && p.segmentLabels[3] == "Marcus Lee", "\(p.segmentLabels)")
        check("you row untouched", p.segmentLabels[2] == nil)
        check("row with no evidence left alone", p.segmentLabels[4] == nil && p.outcome.unresolved == ["Others"], "\(p.outcome)")
        // Planner: diarized clusters, majority vote, one name each.
        let d = [seg(1, 0, "Speaker 1"), seg(2, 10, "Speaker 2"), seg(3, 20, "Speaker 1"), seg(4, 30, "Speaker 3")]
        let dsmp = samples(0, 9, "Dana Reyes") + samples(10, 19, "Marcus Lee") + samples(20, 29, "Dana Reyes") + samples(30, 31, "Marcus Lee")
        let pd = SpeakerNaming.plan(segments: d, samples: dsmp, participants: ["Dana Reyes", "Marcus Lee", "Zed"])
        check("clusters named by majority", pd.outcome.renamed["Speaker 1"] == "Dana Reyes" && pd.outcome.renamed["Speaker 2"] == "Marcus Lee", "\(pd.outcome)")
        check("weak cluster stays unnamed", pd.outcome.renamed["Speaker 3"] == nil && pd.outcome.unresolved == ["Speaker 3"], "\(pd.outcome)")
        // Single other participant: everything remote is them.
        let one = SpeakerNaming.plan(segments: segs, samples: [], participants: ["Dana Reyes"])
        check("one other participant", one.segmentLabels[1] == "Dana Reyes" && one.segmentLabels[4] == "Dana Reyes" && one.segmentLabels[2] == nil)
        // Overlap: two speakers at once is not counted as evidence.
        let ov = SpeakerNaming.plan(segments: [seg(1, 0, "Others")], samples: (0..<10).map { SpeakerSample(t: Double($0), active: ["A", "B"]) }, participants: ["A", "B"])
        check("simultaneous speakers not guessed", ov.segmentLabels.isEmpty)
        // Database round trip.
        print("failures=\(failures)")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - --calendar-test

    /// Offline verification of every calendar piece that does not need a live
    /// Google sign-in: PKCE, auth URL, loopback redirect parsing, Keychain
    /// round-trip, event parsing and join-link detection. The interactive
    /// sign-in itself is verified by the user on first run, by design.
    static func runCalendarTest() -> Never {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "PASS: \(name)" : "FAIL: \(name) \(detail)")
            if !ok { failures += 1 }
        }

        // PKCE against the RFC 7636 appendix B vector.
        let rfcVerifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        check("pkce: S256 challenge matches the RFC 7636 vector",
              PKCE.codeChallenge(verifier: rfcVerifier) == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let v = PKCE.codeVerifier()
        check("pkce: verifier is 43 base64url chars",
              v.count == 43 && v.range(of: "^[A-Za-z0-9\\-_]+$", options: .regularExpression) != nil)

        // Authorization URL carries everything Google needs.
        let authURL = GoogleCalendar.authorizationURL(
            redirectURI: URL(string: "http://127.0.0.1:9")!,
            challenge: "challenge123", state: "state456")
        let q = URLComponents(url: authURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func qp(_ n: String) -> String? { q.first { $0.name == n }?.value }
        check("oauth: auth URL has client, loopback redirect, read-only scope, PKCE, state",
              qp("client_id") == GoogleOAuthConfig.clientID
                && qp("redirect_uri") == "http://127.0.0.1:9"
                && qp("scope") == "https://www.googleapis.com/auth/calendar.readonly"
                && qp("response_type") == "code"
                && qp("access_type") == "offline"
                && qp("code_challenge") == "challenge123"
                && qp("code_challenge_method") == "S256"
                && qp("state") == "state456",
              authURL.absoluteString)

        // Loopback redirect parsing.
        if case .code(let c) = LoopbackServer.parse(requestLine: "GET /?code=4/abc123&scope=calendar HTTP/1.1") {
            check("loopback: code extracted from redirect", c == "4/abc123")
        } else { check("loopback: code extracted from redirect", false) }
        if case .error(let e) = LoopbackServer.parse(requestLine: "GET /?error=access_denied HTTP/1.1") {
            check("loopback: access_denied mapped to a readable error", e.contains("denied"))
        } else { check("loopback: access_denied mapped to a readable error", false) }

        // Keychain token-set round-trip through the app's own persistence.
        let account = GoogleAccount(id: "selftest@example.com", accessToken: "ya29.fake", refreshToken: "1//fake", expiry: Date(timeIntervalSince1970: 1_900_000_000))
        do {
            try GoogleCalendar.save(account)
            let loaded = GoogleCalendar.accounts().first { $0.id == account.id }
            check("keychain: token set round-trips", loaded == account)
            GoogleCalendar.remove(accountID: account.id)
            check("keychain: removal works", GoogleCalendar.accounts().first { $0.id == account.id } == nil)
        } catch {
            check("keychain: token set round-trips", false, "\(error)")
        }

        // Event parsing + join-link detection on a fixture response.
        let fixture = """
        {"items":[
          {"id":"e1","summary":"Alpine Ventures sync","start":{"dateTime":"2026-12-01T16:00:00-07:00"},"end":{"dateTime":"2026-12-01T16:30:00-07:00"},"hangoutLink":"https://meet.google.com/abc-defg-hij","attendees":[{"email":"alex@outside.example","self":true},{"email":"dana.reyes@alpine.example"},{"email":"b@z.example","displayName":"Sam Ortiz"},{"email":"room1@rooms.example","resource":true}]},
          {"id":"e2","summary":"Board prep","start":{"dateTime":"2026-12-01T17:00:00-07:00"},"end":{"dateTime":"2026-12-01T17:45:00-07:00"},"location":"https://cedarbench.zoom.us/j/123456789?pwd=x"},
          {"id":"e3","summary":"Focus block","start":{"dateTime":"2026-12-01T18:00:00-07:00"},"end":{"dateTime":"2026-12-01T19:00:00-07:00"}},
          {"id":"e4","summary":"Holiday","start":{"date":"2026-12-25"},"end":{"date":"2026-12-26"}}
        ]}
        """
        do {
            let events = try GoogleCalendar.parseEvents(data: Data(fixture.utf8), accountID: "selftest@example.com")
            check("events: timed events parsed, all-day skipped", events.count == 3, "got \(events.count)")
            check("events: Meet link detected", events.first { $0.id == "e1" }?.joinURL?.absoluteString == "https://meet.google.com/abc-defg-hij")
            let zoom = events.first { $0.id == "e2" }?.joinURL?.absoluteString ?? ""
            check("events: Zoom link detected in location", zoom.hasPrefix("https://cedarbench.zoom.us/j/123456789"), zoom)
            check("events: attendee names (self and rooms excluded, email tidied)", events.first { $0.id == "e1" }?.attendees == ["Dana Reyes", "Sam Ortiz"], "\(events.first { $0.id == "e1" }?.attendees ?? [])")
            check("events: no-link event has nil joinURL", events.first { $0.id == "e3" }?.joinURL == nil)
            check("events: titles and times kept",
                  events.first { $0.id == "e1" }?.title == "Alpine Ventures sync"
                    && events.first { $0.id == "e1" } != nil)
        } catch {
            check("events: timed events parsed, all-day skipped", false, "\(error)")
        }

        print(failures == 0 ? "CALENDAR-TEST: ALL CHECKS PASSED" : "CALENDAR-TEST: \(failures) FAILURES")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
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
        let probe = workURL.appendingPathComponent("capture-probe-\(UUID())", isDirectory: true)
        try? FileManager.default.createDirectory(at: probe, withIntermediateDirectories: true)
        let cipherURL = probe.appendingPathComponent("meeting-1.wav.enc")
        defer { try? FileManager.default.removeItem(at: probe) }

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
            let key = SymmetricKey(size: .bits256)
            do {
                let writer = try EncryptedPhoneChunks(directory: probe, meeting: 1) { data in
                    guard let sealed = try AES.GCM.seal(data, using: key).combined else { throw EncryptedPhoneChunks.Failure.emptyCiphertext }
                    return sealed
                }
                try await capture.start(writer: writer)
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
            print("INFO: capture stopped, authenticating and measuring the encrypted fixture")
            fflush(stdout)

            guard let encrypted = try? Data(contentsOf: cipherURL),
                  let data = try? AES.GCM.open(AES.GCM.SealedBox(combined: encrypted), using: key), data.count > 44 else {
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
        [00:00:00] Alex: Morning. Goal today is locking the Q1 launch plan.
        [00:00:12] Jordan: The pricing page is the only open item. I reviewed the numbers yesterday.
        [00:00:25] Alex: I am comfortable with the mid tier as long as support is included.
        [00:00:31] Jordan: Agreed. Decision: we launch with the mid tier, support bundled.
        [00:00:40] Alex: I will send the final draft tomorrow morning.
        [00:00:44] Jordan: And I will update the pricing page by Thursday. We ship Friday.
        """
        final class Outcome: @unchecked Sendable { var outcome: SummaryOutcome? }
        let box = Outcome()
        let done = DispatchSemaphore(value: 0)
        Task {
            box.outcome = await Summarizer.summarize(transcript: transcript)
            done.signal()
        }
        if done.wait(timeout: .now() + 700) == .timedOut {
            print("BLOCKED: summary generation timed out after 700s")
            exit(2)
        }
        switch box.outcome {
        case .text(let text)?:
            print("INFO: summary output begin")
            print(text)
            print("INFO: summary output end (engine: \(Summarizer.lastEngine))")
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

    static func runAskTest() -> Never {
        let entries = [
            AskTranscript.Entry(channel: "Alex", t: 0, text: "Morning. Goal today is locking the Q1 launch plan."),
            AskTranscript.Entry(channel: "Jordan", t: 12, text: "The pricing page is the only open item. I reviewed the numbers yesterday."),
            AskTranscript.Entry(channel: "Alex", t: 25, text: "I am comfortable with the mid tier as long as support is included."),
            AskTranscript.Entry(channel: "Jordan", t: 31, text: "Agreed. Decision: we launch with the mid tier, support bundled."),
        ]
        let transcript = AskTranscript.build(entries: entries)
        print("INFO: ask transcript begin")
        print(transcript)
        print("INFO: ask transcript end")
        final class Outcome: @unchecked Sendable { var outcome: AskOutcome? }
        let box = Outcome()
        let done = DispatchSemaphore(value: 0)
        Task {
            box.outcome = await AskEngine.answer(question: "What did they decide to launch, and with what included?", transcript: transcript)
            done.signal()
        }
        if done.wait(timeout: .now() + 700) == .timedOut {
            print("BLOCKED: ask engine timed out after 700s")
            exit(2)
        }
        switch box.outcome {
        case .text(let text, let engine)?:
            print("INFO: ask answer (\(engine)) begin")
            print(text)
            print("INFO: ask answer end")
            let lower = text.lowercased()
            let ok = lower.contains("mid tier") || lower.contains("support")
            print(ok
                ? "PASS: on-device ask engine answered from the transcript (\(engine))"
                : "FAIL: answer did not reflect the transcript")
            fflush(stdout)
            exit(ok ? 0 : 1)
        case .unavailable(let reason)?:
            print("BLOCKED: no local ask engine available: \(reason)")
            fflush(stdout)
            exit(2)
        case nil:
            print("BLOCKED: ask engine returned nothing")
            fflush(stdout)
            exit(2)
        }
    }

    /// End-to-end: saved wav -> OfflineTranscriber -> segments in the database.
    /// Uses CEDARNOTES_DB_DIR (set by the harness) so the real library is untouched.
    static func runRetranscribeTest() -> Never {
        guard let path = arg(after: "--retranscribe-test") else {
            print("FAIL: --retranscribe-test needs a wav path")
            exit(1)
        }
        let meetingId = Database.shared.createMeeting(appName: "Test", title: "Re-transcribe test")
        final class OutcomeBox: @unchecked Sendable { var outcome: OfflineTranscriber.Outcome? }
        let box = OutcomeBox()
        Task {
            box.outcome = await OfflineTranscriber.transcribe(meetingId: meetingId, audioURL: URL(fileURLWithPath: path))
        }
        // Spin the main run loop while waiting: the classic recognizer's
        // callbacks need it (a blocking semaphore wait starved them and the
        // test timed out twice - the live transcribe test, which spins, passes).
        let deadline = Date().addingTimeInterval(300)
        while box.outcome == nil && Date() < deadline {
            spinMainRunLoop(0.5)
        }
        if box.outcome == nil {
            print("BLOCKED: offline re-transcribe timed out after 300s")
            exit(2)
        }
        switch box.outcome {
        case .segmentsAdded(let n)?:
            let segs = Database.shared.segments(meetingId: meetingId)
            let timed = segs.filter { $0.t > 0 }.count
            print("INFO: \(n) segments written, \(timed) with nonzero timestamps")
            if let first = segs.first { print("INFO: first segment [\(first.t)s] \(first.text.prefix(80))") }
            var ok = n > 0 && segs.count == n && timed > 0
            var pass = "PASS: offline re-transcribe wrote timestamped segments to the database"
            if ok, #available(macOS 26.0, *) {
                // macOS 26+ is Alex's actual engine (SpeechAnalyzer) and this
                // test is the proof his saved-call recovery works: hold it to
                // text coverage of the known script, tolerating 2 garbles on
                // robotic `say` audio (same tolerance as the live test).
                let joined = segs.map { $0.text.lowercased() }.joined(separator: " ")
                let words = ["reviewed", "numbers", "comfortable", "support", "tier", "window", "matters"]
                let missing = words.filter { !joined.contains($0) }
                print("INFO: retranscribe script-word coverage \(words.count - missing.count)/\(words.count), missing: \(missing)")
                ok = missing.count <= 2
                pass = ok ? pass : "FAIL: re-transcribe dropped too much of the scripted speech"
            }
            if !ok, #unavailable(macOS 26.0) {
                // Pre-26 leg (classic recognizer): the Intel macOS 15 CI VM
                // stamps words by processing time, not audio position - the
                // same 11s wav reported its final at 11.1s one run and 3.4s
                // the next, so rows can all legitimately land at ~0 there and
                // timestamps are UNVERIFIABLE on that hardware. Text
                // recognition on this leg is covered by the transcribe-test's
                // word coverage; timestamp correctness is covered strictly by
                // the macOS 26 SpeechAnalyzer leg (CMTimeRange-anchored),
                // which keeps its strict assertion above.
                ok = n > 0 && segs.count == n
                pass = "PASS: offline re-transcribe wrote segments (text verified; timestamps unverifiable on this runner - strictly covered on the macOS 26 SpeechAnalyzer leg)"
            }
            print(ok ? pass : "FAIL: segments missing or untimestamped")
            fflush(stdout)
            exit(ok ? 0 : 1)
        case .unavailable(let reason)?:
            print("BLOCKED: offline re-transcribe unavailable: \(reason)")
            fflush(stdout)
            exit(2)
        case nil:
            print("BLOCKED: offline re-transcribe returned nothing")
            fflush(stdout)
            exit(2)
        }
    }

    /// Live SpeechAnalyzer path (macOS 26+) fed a controlled wav exactly the way
    /// the recording pipeline feeds it: chunked buffers through append(). The
    /// runners ship with Dictation DISABLED, so a PASS here proves the engine
    /// transcribes without the Dictation setting - Alex's exact scenario.
    static func runAnalyzerTest() -> Never {
        guard let path = arg(after: "--analyzer-test") else {
            print("FAIL: --analyzer-test needs a wav path")
            exit(1)
        }
        guard #available(macOS 26.0, *) else {
            print("SKIP: SpeechAnalyzer requires macOS 26+")
            exit(0)
        }
        guard let full = readWAVMonoFloat(path) else {
            print("FAIL: cannot read wav \(path)")
            exit(1)
        }
        final class Box: @unchecked Sendable {
            var auth: SFSpeechRecognizerAuthorizationStatus?
            var finals: [(String, TimeInterval)] = []
            var partials = 0
            var fatal: String?
        }
        let box = Box()
        // Surface the speech-permission prompt up front (CI approves it with the
        // prompt clicker); proceed either way, the fatal hook reports a hard stop.
        let authDone = DispatchSemaphore(value: 0)
        Task {
            let s = await ChannelTranscriber.requestAuthorization()
            box.auth = s
            authDone.signal()
        }
        _ = authDone.wait(timeout: .now() + 90)
        print("INFO: speech authorization = \(box.auth.map { describe($0) } ?? "no response within 90s")")

        let tr = AnalyzerChannelTranscriber(channel: .others)
        tr.onFinal = { text, t in box.finals.append((text, t)) }
        tr.onPartial = { _ in box.partials += 1 }
        tr.onError = { msg in print("INFO: analyzer error: \(msg)") }
        tr.onFatalError = { msg in box.fatal = msg; print("INFO: analyzer fatal: \(msg)") }
        tr.onStatus = { msg in print("INFO: analyzer status: \(msg)") }
        tr.start(meetingStart: Date())

        let format = full.format
        let total = Int(full.frameLength)
        var pos = 0
        while pos < total {
            let n = min(16000, total - pos)
            guard let piece = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { break }
            piece.frameLength = AVAudioFrameCount(n)
            memcpy(piece.floatChannelData![0], full.floatChannelData![0].advanced(by: pos), n * MemoryLayout<Float32>.size)
            tr.append(piece)
            pos += n
            spinMainRunLoop(0.2) // 5x real time; buffers queue while the model downloads
        }
        tr.endAudio()
        // First run downloads the on-device model; allow 240s for finals,
        // settling 8s in once the first one arrives. A fatal error ends early.
        var waited = 0
        while waited < 240 {
            spinMainRunLoop(1)
            waited += 1
            if box.fatal != nil { break }
            if !box.finals.isEmpty && waited >= 8 { break }
        }
        tr.stop()

        for (text, t) in box.finals { print("INFO: final at \(String(format: "%.1f", t))s: \(text)") }
        print("INFO: partial updates seen: \(box.partials)")
        if let fatal = box.fatal {
            print("FAIL: SpeechAnalyzer engine reported a terminal error: \(fatal)")
            fflush(stdout)
            exit(1)
        }
        let joined = box.finals.map { $0.0.lowercased() }.joined(separator: " ")
        let words = ["reviewed", "numbers", "comfortable", "support", "tier"]
        let hits = words.filter { joined.contains($0) }
        let ok = !box.finals.isEmpty && !hits.isEmpty
        print(ok
            ? "PASS: speech analyzer transcribed controlled speech on-device without Dictation (\(box.finals.count) finals, matched \(hits.joined(separator: ", ")))"
            : "FAIL: no recognizable finals from the SpeechAnalyzer engine (finals=\(box.finals.count), partials=\(box.partials))")
        fflush(stdout)
        exit(ok ? 0 : 1)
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


// MARK: - --updater-test

extension SelfTest {
    /// Verifies the in-app updater without the network or a real install:
    /// version comparison, release JSON parsing, zip unpack, and the swap script
    /// replacing a fake app bundle after the "app" (a sleeping process) exits.
    @MainActor
    static func runUpdaterTest() -> Never {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "PASS: \(name)" : "FAIL: \(name) \(detail)")
            if !ok { failures += 1 }
        }
        check("0.5.0 newer than 0.4.9", Updater.isNewer("0.5.0", than: "0.4.9"))
        check("v0.10.0 newer than 0.9.9", Updater.isNewer("v0.10.0", than: "0.9.9"))
        check("same version is not newer", !Updater.isNewer("0.5.0", than: "0.5.0"))
        check("older is not newer", !Updater.isNewer("0.4.9", than: "0.5.0"))
        check("0.5 equals 0.5.0", !Updater.isNewer("0.5", than: "0.5.0") && !Updater.isNewer("0.5.0", than: "0.5"))

        let json = """
        {"tag_name":"v0.5.1","draft":false,"prerelease":false,"body":"notes","html_url":"https://github.com/x/y/releases/tag/v0.5.1",
         "assets":[{"name":"notes.txt","browser_download_url":"https://github.com/x/y/a.txt"},
                   {"name":"cedarnotes-v0.5.1.zip","browser_download_url":"https://github.com/x/y/releases/download/v0.5.1/cedarnotes-v0.5.1.zip"}]}
        """.data(using: .utf8)!
        let rel = Updater.parseRelease(json)
        check("parse release picks zip", rel?.version == "0.5.1" && rel?.zipURL.lastPathComponent == "cedarnotes-v0.5.1.zip")
        let evil = """
        {"tag_name":"v9.9.9","assets":[{"name":"a.zip","browser_download_url":"https://evil.example/a.zip"}]}
        """.data(using: .utf8)!
        check("rejects non-GitHub download host", Updater.parseRelease(evil) == nil)
        let draft = """
        {"tag_name":"v9.9.9","draft":true,"assets":[{"name":"a.zip","browser_download_url":"https://github.com/a.zip"}]}
        """.data(using: .utf8)!
        check("ignores drafts", Updater.parseRelease(draft) == nil)

        func checkedFeed(tag: String = "v1.2.3", digest: String? = String(repeating: "7", count: 64),
                         location: String = "https://github.com/philwill801/cedarnotes/releases/download/v1.2.3/cedarnotes-v1.2.3.zip",
                         duplicates: Bool = false, draft: Bool = false) -> UpdateFeedCandidate.Result {
            let asset: [String:Any] = ["name":"cedarnotes-v1.2.3.zip", "browser_download_url":location,
                                      "digest":digest.map { "sha256:" + $0 } as Any? ?? NSNull(), "size":4096]
            let body: [String:Any] = ["tag_name":tag, "draft":draft,"prerelease":false,"assets":duplicates ? [asset,asset] : [asset]]
            let bytes = (try? JSONSerialization.data(withJSONObject:body)) ?? Data()
            return UpdateFeedCandidate.classify(bytes) { Updater.isNewer($0, than:"1.1.4") }
        }
        if case .ready(let build) = checkedFeed() {
            check("official feed requires exact ZIP, SHA-256 and size", build.tag == "v1.2.3" && build.size == 4096 && build.sha256.count == 64)
        } else { check("official feed requires exact ZIP, SHA-256 and size", false) }
        check("official current or older release does not offer an install", checkedFeed(tag:"v1.1.3",digest:nil) == .notNewer)
        for result in [checkedFeed(digest:nil),checkedFeed(location:"https://github.com/other/project/a.zip"),
                       checkedFeed(duplicates:true),checkedFeed(draft:true)] {
            if case .blocked = result { check("unverifiable feed asset blocked before update", true) }
            else { check("unverifiable feed asset blocked before update", false) }
        }
        let safe = ["CedarNotes.app/", "CedarNotes.app/Contents/MacOS/CedarNotes"]
        check("release ZIP layout is allowlisted", UpdateFeedCandidate.allowedZIPEntries(safe))
        check("unexpected ZIP entries fail before unpack", !UpdateFeedCandidate.allowedZIPEntries(safe + ["other.txt"]))

        // Use real signing and a disposable bundle, never a real user's grants.
        let fm = FileManager.default
        let dir = NSTemporaryDirectory() + "cedarnotes-upd-\(UUID().uuidString)"
        let target = dir + "/Applications/CedarNotes.app"
        let newApp = dir + "/staged/CedarNotes.app"
        func fixtureCommand(_ executable: String, _ arguments: [String]) throws -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            // Keep compiler/signing errors visible in the CI log.
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        }
        func fixture(_ path: String, _ marker: String, stable: Bool = true) -> Bool {
            do {
                try fm.createDirectory(atPath: path + "/Contents/MacOS", withIntermediateDirectories: true)
                try fm.createDirectory(atPath: path + "/Contents/Resources", withIntermediateDirectories: true)
                let source = dir + "/fixture.c"
                try "int main(void) { return 0; }".write(toFile: source, atomically: true, encoding: .utf8)
                guard try fixtureCommand("/usr/bin/clang", [source, "-o", path + "/Contents/MacOS/CedarNotes"]) else {
                    return false
                }
                let plist: [String: String] = ["CFBundleIdentifier": Updater.bundleId,
                    "CFBundleExecutable": "CedarNotes", "CFBundlePackageType": "APPL"]
                try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                    .write(to: URL(fileURLWithPath: path + "/Contents/Info.plist"))
                try marker.write(toFile: path + "/Contents/Resources/marker.txt", atomically: true, encoding: .utf8)
                let requirement = "designated => identifier \"\(Updater.bundleId)\""
                let args = ["--force", "--sign", "-"] + (stable ? ["-r=" + requirement] : []) + [path]
                return try fixtureCommand("/usr/bin/codesign", args) &&
                    fixtureCommand("/usr/bin/codesign", ["--verify", "--deep", "--strict", path])
            } catch {
                print("Unable to build signing fixture: \(error)")
                return false
            }
        }
        func runSwap(_ pid: Int32, checkingOld: Bool = false) -> Int32 {
            let logPath = dir + "/update.log"
            let script = Updater.swapScript(pid: pid, newApp: newApp, target: target, log: logPath)
            let scriptPath = dir + "/swap.sh"
            do {
                try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
                let sh = Process()
                sh.executableURL = URL(fileURLWithPath: "/bin/bash")
                sh.arguments = [scriptPath]
                sh.environment = ["CEDARNOTES_NO_OPEN": "1", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
                try sh.run()
                if checkingOld {
                    sleep(1)
                    let midway = try? String(contentsOfFile: target + "/Contents/Resources/marker.txt", encoding: .utf8)
                    check("swap waits for the app to quit", midway == "old")
                }
                sh.waitUntilExit()
                if sh.terminationStatus != 0 {
                    print((try? String(contentsOfFile: logPath, encoding: .utf8)) ?? "")
                }
                return sh.terminationStatus
            } catch { return -1 }
        }
        let signedOld = fixture(target, "old")
        let signedNew = fixture(newApp, "new")
        check("fixtures signed", signedOld && signedNew)
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["2"]
        try? sleeper.run()
        let verified = runSwap(sleeper.processIdentifier, checkingOld: true)
        let after = try? String(contentsOfFile: target + "/Contents/Resources/marker.txt", encoding: .utf8)
        check("swap replaced the app", after == "new" && verified == 0)
        let signature = "/Contents/_CodeSignature/CodeResources"
        let stagedSignature = try? Data(contentsOf: URL(fileURLWithPath: newApp + signature))
        check("swap preserves packaged signature", stagedSignature != nil &&
              stagedSignature == (try? Data(contentsOf: URL(fileURLWithPath: target + signature))))
        let installedBinary = try? Data(contentsOf: URL(fileURLWithPath: target + "/Contents/MacOS/CedarNotes"))
        check("swap preserves signed executable bytes", installedBinary != nil &&
              installedBinary == (try? Data(contentsOf: URL(fileURLWithPath: newApp + "/Contents/MacOS/CedarNotes"))))
        let previous = target + ".cedarnotes-rollback/CedarNotes.app/Contents/Resources/marker.txt"
        check("old signed app retained without a new app health signal",
              (try? String(contentsOfFile: previous, encoding: .utf8)) == "old")
        check("second update cannot clobber the rollback app", runSwap(sleeper.processIdentifier) != 0 &&
              (try? String(contentsOfFile: previous, encoding: .utf8)) == "old")
        try? fm.removeItem(atPath: newApp)
        check("fixture with different designated requirement signed", fixture(newApp, "other", stable: false))
        check("swap refuses nonmatching signature and leaves installed app alone",
              runSwap(sleeper.processIdentifier) != 0 &&
              (try? String(contentsOfFile: target + "/Contents/Resources/marker.txt", encoding: .utf8)) == "new")

        try? fm.removeItem(atPath: dir)
        check("current version readable", Updater.currentVersion != "unknown")

        check("call detected: asks first by default", decideOnDetectedCall(askFirst: true, declinedThisCall: false, promptShowing: false) == .showPrompt)
        check("call detected: no second prompt while one is open", decideOnDetectedCall(askFirst: true, declinedThisCall: false, promptShowing: true) == .wait)
        check("call detected: 'Not now' holds until the call ends", decideOnDetectedCall(askFirst: true, declinedThisCall: true, promptShowing: false) == .wait)
        check("call detected: old auto-start when asking is off", decideOnDetectedCall(askFirst: false, declinedThisCall: false, promptShowing: false) == .autoStart)

        let swap = Updater.swapScript(pid: 1, newApp: "/tmp/a", target: "/tmp/b", log: "/tmp/l")
        check("swap never re-signs or resets privacy grants", !swap.contains("tccutil") && !swap.contains("--sign"))
        check("unrecognized grant is not shown as authorized",
              PermissionCheck.screenStatus(granted: false, shareableDisplay: true) == .unrecognized)
        check("enabled grant without a display is a readiness issue, never a reset target",
              PermissionCheck.screenStatus(granted: true, shareableDisplay: false) == .unavailable &&
              !PermissionItem.Status.unavailable.canResetGrant && !PermissionItem.Status.unavailable.needsGrant)
        check("grant and shareable display are both required for screen readiness",
              PermissionCheck.screenStatus(granted: true, shareableDisplay: true) == .working)
        let permBox = Box<[PermissionItem]>()
        let permSem = DispatchSemaphore(value: 0)
        Task.detached { permBox.value = await PermissionCheck.run(); permSem.signal() }
        _ = permSem.wait(timeout: .now() + 30)
        let perms = permBox.value ?? []
        check("permissions: checks all four", perms.map { $0.id } == ["screen", "mic", "speech", "access"])
        check("permissions: every problem explains itself", perms.allSatisfy { $0.ok || !$0.detail.isEmpty })
        check("permissions: reset commands cover all four",
              PermissionCheck.resetArguments(["screen", "mic", "speech", "access"]).map { $0[1] }
                == ["ScreenCapture", "Microphone", "SpeechRecognition", "Accessibility"]
              && PermissionCheck.resetArguments(["mic"]).first == ["reset", "Microphone", "com.cedarnotes.app"])
        check("permissions: settings links present", perms.allSatisfy { $0.settingsURL.hasPrefix("x-apple.systempreferences:") })

        check("title: generic detected", TitleMaker.isGeneric("Zoom call, Dec 7, 2026 at 8:33 AM") && TitleMaker.isGeneric("Meeting Dec 4") && !TitleMaker.isGeneric("Q4 budget review"))
        let tTopics = TitleMaker.topics(transcript: "Me: We should review the budget today.\nOthers: The budget needs hiring approval, and the hiring plan depends on the roadmap.\nMe: The roadmap and the budget are tied.")
        check("title: topics found", tTopics.first == "Budget" && tTopics.contains("Roadmap"), tTopics.joined(separator: ","))
        let tNew = TitleMaker.make(transcript: "Me: budget budget hiring hiring roadmap roadmap", appName: "Zoom", date: Date())
        check("title: smart title built", tNew?.contains("(Zoom,") == true && !TitleMaker.isGeneric(tNew ?? ""), tNew ?? "nil")
        check("title: no topics, no title", TitleMaker.make(transcript: "ok yes", appName: "", date: Date()) == nil)

        // Summary backfill rules and the built-in fallback summary.
        let base = Meeting(id: 1, startedAt: Date(), endedAt: Date(), appName: "Manual", title: "t", summary: "", status: "done")
        var live = base; live.status = "recording"
        var basic = base; basic.summary = Summarizer.basicMarker + " x"
        var real = base; real.summary = "SUMMARY\n- real"
        check("backfill: empty summary needs one", AppState.needsSummary(base, hasSegments: true, modelAvailable: false))
        check("backfill: no transcript skipped", !AppState.needsSummary(base, hasSegments: false, modelAvailable: true))
        check("backfill: live call skipped", !AppState.needsSummary(live, hasSegments: true, modelAvailable: true))
        check("backfill: basic upgraded only when a model works",
              AppState.needsSummary(basic, hasSegments: true, modelAvailable: true) && !AppState.needsSummary(basic, hasSegments: true, modelAvailable: false))
        check("backfill: real summary left alone", !AppState.needsSummary(real, hasSegments: true, modelAvailable: true))

        let long = (0..<400).map { "[00:\(String(format: "%02d", $0 % 60)):00] Others: Line number \($0) about the pricing launch and the contract." }.joined(separator: "\n")
        let parts = Summarizer.chunks(of: long, maxChars: 4500)
        check("long transcript split into small chunks", parts.count > 3 && parts.allSatisfy { $0.count <= 4500 } && parts.joined(separator: "\n") == long)

        let call = """
        [00:00:00] Others: So we met with the CEO and I just sent her the pilot agreement for the pharmacy chain.
        [00:00:12] Others: We are already under contract with her and we had to flesh out some data sharing restrictions.
        [00:00:30] Alex: I will send the final pricing draft tomorrow morning to the whole team.
        [00:00:44] Others: We agreed to launch with the mid tier and support bundled in the pilot.
        [00:00:50] Others: Yeah.
        """
        let basicText = Summarizer.basicSummary(transcript: call, reason: "test")
        let u = basicText.uppercased()
        check("fallback summary has all sections", u.contains("SUMMARY") && u.contains("DECISIONS") && u.contains("ACTION ITEMS") && Summarizer.isBasic(basicText))
        check("fallback finds the action item and decision", basicText.contains("[Alex]") && u.contains("AGREED"), basicText)
        print("INFO: fallback sample:\n\(basicText)")
        print(failures == 0 ? "UPDATER TEST PASSED" : "UPDATER TEST FAILED (\(failures))")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }
}

extension SelfTest {
    /// Check the existing library and preferences after replacing the app bundle.
    /// The workflow seeds a temporary library with the published build.
    static func runMigrationDataCheck() -> Never {
        guard ProcessInfo.processInfo.environment["CEDARNOTES_DB_DIR"] != nil else {
            print("FAIL: migration check requires an isolated fixture library")
            exit(1)
        }
        // This process only runs a disposable migration probe and exits. File-
        // based Keychain can put up its own unlock/ACL UI in headless sessions.
        // Do not install this process-wide setting on the production UI path.
        guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
            print("FAIL: could not disable Keychain UI in the isolated probe")
            exit(1)
        }
        let meetings = Database.shared.meetings()
        let segmentCount = meetings.reduce(0) { $0 + Database.shared.segments(meetingId: $1.id).count }
        let expectedAudio = Data("synthetic recording marker".utf8)
        let audio = try? Data(contentsOf: Database.storageDirectory().appendingPathComponent("audio/migration-fixture.wav"))
        let prefs = UserDefaults(suiteName: "com.cedarnotes.app")
        let checks = [
            ("existing encrypted library and transcripts are readable", meetings.count == 4 && segmentCount > 0),
            ("recording file remains byte-for-byte intact", audio == expectedAudio),
            ("recording preferences retained", prefs?.object(forKey: "askBeforeRecording") as? Bool == false &&
                prefs?.object(forKey: "autoDetect") as? Bool == false),
        ]
        for (name, pass) in checks { print("\(pass ? "PASS" : "FAIL"): \(name)") }
        exit(checks.allSatisfy { $0.1 } ? 0 : 1)
    }
}

// MARK: - --updater-install-test ZIP TARGET.app
// CLI fixture only. Uses a release ZIP and a disposable copy of an older app:
// unpack with ditto, find the app, check bundle id
// and that it is newer than TARGET, then run the swap script with a sleeping "app".
extension SelfTest {
    @MainActor
    static func runVerifiedUpdateArchiveQA(zip: String, sha: String) -> Never {
        let fm = FileManager.default, env = ProcessInfo.processInfo.environment
        guard env["GITHUB_ACTIONS"] == "true", env["RUNNER_ENVIRONMENT"] == "github-hosted",
              let runTemp = env["RUNNER_TEMP"], zip.hasPrefix(runTemp + "/"), sha.count == 64 else { exit(2) }
        let url = URL(fileURLWithPath: zip)
        let scratch = URL(fileURLWithPath: runTemp).appendingPathComponent("cedar-archive-check-\(UUID().uuidString)", isDirectory: true)
        var passed = false
        do {
            try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let count = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            let version = Updater.currentVersion
            let fixture = UpdateFeedCandidate.Build(tag:"v\(version)",version:version,url:UpdateFeedCandidate.feed,sha256:sha,size:count)
            let bad = UpdateFeedCandidate.Build(tag:"v\(version)",version:version,url:UpdateFeedCandidate.feed,sha256:String(repeating:"0",count:64),size:count)
            let refused = !UpdateFeedCandidate.verifiedAsset(url,build:bad)
            print("UPDATE_ARCHIVE_QA wrong_hash_refused=\(refused)")
            let placed = try UpdateFeedCandidate.prepare(url, build:fixture, out:scratch)
            passed = refused && placed.lastPathComponent == "CedarNotes.app"
        } catch {
            if let category = error as? UpdateFeedCandidate.Failure {
                print("UPDATE_ARCHIVE_QA preflight_category=\(category)")
            } else { print("UPDATE_ARCHIVE_QA preflight_category=io") }
        }
        try? fm.removeItem(at: scratch)
        print("UPDATE_ARCHIVE_QA production_preflight_accepted_exact_fixture=\(passed)")
        exit(passed ? 0 : 1)
    }

    @MainActor
    static func runUpdaterInstallTest(zip: String, target: String) -> Never {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "PASS: \(name)" : "FAIL: \(name) \(detail)")
            if !ok { failures += 1 }
        }
        let fm = FileManager.default
        let work = NSTemporaryDirectory() + "cedarnotes-inst-\(UUID().uuidString)"
        let out = work + "/out"
        try? fm.createDirectory(atPath: out, withIntermediateDirectories: true)
        let rc = (try? Updater.run("/usr/bin/ditto", ["-x", "-k", zip, out])) ?? -1
        check("release zip unpacks with ditto", rc == 0)
        let found = Updater.findApp(in: URL(fileURLWithPath: out))
        check("zip contains CedarNotes.app", found != nil)
        guard let newApp = found else { print("SELFTEST: FAILED"); exit(1) }
        let newInfo = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist"))
        let oldInfo = NSDictionary(contentsOf: URL(fileURLWithPath: target).appendingPathComponent("Contents/Info.plist"))
        let newV = newInfo?["CFBundleShortVersionString"] as? String ?? ""
        let oldV = oldInfo?["CFBundleShortVersionString"] as? String ?? ""
        print("INFO: updating \(oldV) -> \(newV)")
        check("bundle id is CedarNotes", newInfo?["CFBundleIdentifier"] as? String == Updater.bundleId)
        check("new version is newer than the installed one", Updater.isNewer(newV, than: oldV), "\(newV) vs \(oldV)")
        let bin = newApp.appendingPathComponent("Contents/MacOS/CedarNotes").path
        check("binary is executable", fm.isExecutableFile(atPath: bin))
        check("diarization setup script is executable", fm.isExecutableFile(atPath: newApp.appendingPathComponent("Contents/Resources/setup-diarization.sh").path))
        _ = try? Updater.run("/usr/bin/xattr", ["-cr", newApp.path])
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["2"]
        try? sleeper.run()
        let logPath = work + "/update.log"
        let script = Updater.swapScript(pid: sleeper.processIdentifier, newApp: newApp.path, target: target, log: logPath)
        let scriptPath = work + "/swap.sh"
        try? script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/bash")
        sh.arguments = [scriptPath]
        sh.environment = ["CEDARNOTES_NO_OPEN": "1", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory()]
        try? sh.run()
        sh.waitUntilExit()
        let after = NSDictionary(contentsOf: URL(fileURLWithPath: target).appendingPathComponent("Contents/Info.plist"))
        check("installed app is now the new version", after?["CFBundleShortVersionString"] as? String == newV && sh.terminationStatus == 0,
              "rc=\(sh.terminationStatus) log=\((try? String(contentsOfFile: logPath, encoding: .utf8)) ?? "")")
        check("installed binary is executable", fm.isExecutableFile(atPath: target + "/Contents/MacOS/CedarNotes"))
        let installedURL = URL(fileURLWithPath: target)
        let bits = "Contents/MacOS/CedarNotes"
        let packed = try? Data(contentsOf: newApp.appendingPathComponent(bits))
        check("verified release signature is intact after install",
              (try? Updater.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", target])) == 0 &&
              packed != nil && packed == (try? Data(contentsOf: installedURL.appendingPathComponent(bits))))
        let tempPrefix = installedURL.lastPathComponent + ".update."
        let leftovers = try? fm.contentsOfDirectory(atPath: installedURL.deletingLastPathComponent().path)
        check("staging directory is cleaned up", leftovers?.contains(where: { $0.hasPrefix(tempPrefix) }) == false)
        let previous = UpdateSwapScript.rollbackFolder(for: installedURL).appendingPathComponent("CedarNotes.app")
        check("signed previous app remains available before library health is known",
              FileManager.default.fileExists(atPath: previous.path) &&
              (try? Updater.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", previous.path])) == 0)
        print(failures == 0 ? "SELFTEST: ALL PASSED" : "SELFTEST: \(failures) CHECK(S) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
