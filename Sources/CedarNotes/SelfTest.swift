import Foundation
import Speech
import AVFoundation
import ScreenCaptureKit

/// Headless runtime verification, used by CI:
///   CedarNotes --selftest <fixturesDir> <workDir>
///
/// Runs the app's real import -> SQLite -> export path against the test
/// fixtures inside the actual app binary, then reports macOS
/// privacy-permission state read-only (nothing is requested, prompted,
/// or recorded). Exits non-zero if any functional check fails.
enum SelfTest {
    static var invoked: Bool { CommandLine.arguments.contains("--selftest") }

    private final class Box: @unchecked Sendable { var value = "timed out after 20s" }

    static func run() -> Never {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("\(ok ? "PASS" : "FAIL"): \(name)\(detail.isEmpty ? "" : " (\(detail))")")
            if !ok { failures += 1 }
        }

        let args = CommandLine.arguments
        let fixtures = URL(fileURLWithPath: args.count > 2 ? args[2] : "tests/ImporterTests/fixtures")
        let work = URL(fileURLWithPath: args.count > 3 ? args[3] : NSTemporaryDirectory() + "cedarnotes-selftest")

        try? FileManager.default.removeItem(at: work)
        let dbDir = work.appendingPathComponent("db", isDirectory: true)
        try? FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true)
        setenv("CEDARNOTES_DB_DIR", dbDir.path, 1)

        // 1. Import through the app's exact path (NotesImporter -> Database).
        let imported = NotesImporter.collect(from: [fixtures])
        check("import: fixtures collected", imported.count == 4, "got \(imported.count)")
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
            added += 1
        }
        let stored = Database.shared.meetings()
        check("store: meetings persisted in SQLite", stored.count == added && added > 0, "\(stored.count) of \(added)")
        let expectedSegs = imported.reduce(0) { $0 + $1.segments.count }
        let segCount = stored.reduce(0) { $0 + Database.shared.segments(meetingId: $1.id).count }
        check("store: every imported segment round-tripped through SQLite", segCount == expectedSegs && segCount > 0, "\(segCount) of \(expectedSegs)")
        // "onboarding" is in the Zoom fixture's transcript text (speaker labels are
        // stripped into channels, so a name is not a valid search term).
        check("store: full-text search finds imported content", !Database.shared.search("onboarding").isEmpty)

        // 2. Export through the app's exact path (Database -> NotesExporter).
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

        // 3. Read-only privacy probes: what a fresh, unconsented Mac reports.
        print("INFO: speechRecognition authorization = \(describe(SFSpeechRecognizer.authorizationStatus()))")
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        print("INFO: speech recognizer available = \(recognizer?.isAvailable ?? false), on-device supported = \(recognizer?.supportsOnDeviceRecognition ?? false)")
        print("INFO: microphone authorization = \(describe(AVCaptureDevice.authorizationStatus(for: .audio)))")
        let plistOK = Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil
            && Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil
            && Bundle.main.object(forInfoDictionaryKey: "NSScreenCaptureUsageDescription") != nil
        check("permissions: all usage descriptions present in built app", plistOK)

        if #available(macOS 14.4, *) {
            let box = Box()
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
            print("INFO: ScreenCaptureKit shareable-content probe = \(box.value)")
        } else {
            print("INFO: ScreenCaptureKit probe skipped (needs macOS 14.4+)")
        }

        print(failures == 0 ? "SELFTEST: ALL CHECKS PASSED" : "SELFTEST: \(failures) CHECK(S) FAILED")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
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
