import Foundation
import SwiftUI
import AppKit
import AVFoundation
import CryptoKit

/// One mid-call question and its on-device answer, shown in the meeting view.
struct MeetingQA: Identifiable {
    let id = UUID()
    let question: String
    var answer: String
    var engine: String?
    var pending: Bool
}

/// Central orchestrator: capture, transcription, detection, summaries, speaker splitting.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    enum RecordingState: Equatable {
        case idle
        case starting
        case recording(meetingId: Int64, startedAt: Date, appName: String)
    }

    @Published private(set) var recording: RecordingState = .idle
    @Published var liveYou: String = ""
    @Published var liveOthers: String = ""
    @Published var meetings: [Meeting] = []
    @Published var statusLine: String = ""
    @Published private(set) var startupLibraryPhase = LibraryStartupPhase.opening
    var startupLibraryReady: Bool { startupLibraryPhase == .ready }
    @Published private(set) var recoveryUnlockInProgress = false
    @Published private(set) var recoveryUnlockProblem: String?
    @Published private(set) var recoveryProgressMessage: String?
    private let libraryOpenLane = DispatchQueue(label: "com.cedarnotes.library-open", qos: .userInitiated)
    @Published private(set) var captureNotices: [Int64: String] = [:]
    @Published var importStatus: String = ""
    @Published var autoDetect: Bool {
        didSet { UserDefaults.standard.set(autoDetect, forKey: "autoDetect") }
    }

    /// Ask before recording a detected call (default on). Off = old auto-start.
    @Published var askBeforeRecording: Bool {
        didSet { UserDefaults.standard.set(askBeforeRecording, forKey: "askBeforeRecording") }
    }
    private var declinedThisCall = false
    private var inactiveStreak = 0

    @Published var workingOnMeeting: Set<Int64> = [] // summarizing / splitting in progress
    @Published var calendarStatus: String = ""
    /// Why the last manual Summarize produced nothing, by meeting id.
    /// Result of the in-app speaker-detection setup (empty = idle).
    /// Plain-language result of automatic speaker naming, per meeting.
    @Published var speakerTagNotice: [Int64: String] = [:]
    @Published var speakerSetupStatus: String = ""
    @Published var summaryErrors: [Int64: String] = [:]
    /// Window selection lives here so the menu bar and record-start can drive it.
    @Published var selectedMeetingId: Int64?
    /// Mid-call Q&A, per meeting id (in memory this version).
    @Published private(set) var qas: [Int64: [MeetingQA]] = [:]

    private let converter = PCMConverter()
    private var systemAudio: SystemAudioCapture?
    private var mic: MicCapture?
    private var phoneCapture: PhoneCapture?
    private var youTranscriber: (any LiveChannelTranscribing)?
    private var othersTranscriber: (any LiveChannelTranscribing)?
    private var manualSession = false
    private var detectorTimer: Timer?
    private var speakerTagger: SpeakerTagger?
    private var candidateStreak = 0
    private var silenceStreak = 0
    private var idleTimer: Timer?
    private var finishingCapture = false
    private var libraryBackupInProgress = false
    private var recordingActivity: RecordingActivity?
    private var skipAutomaticSpeakerSplit: Set<Int64> = []
    private var resumedMeetings: Set<Int64> = []
    private var noCaptureWarned = false
    private var sleepObserver: NSObjectProtocol?
    private var permissionsChecked = false

    private init() {
        autoDetect = UserDefaults.standard.object(forKey: "autoDetect") as? Bool ?? true
        askBeforeRecording = UserDefaults.standard.object(forKey: "askBeforeRecording") as? Bool ?? true
        statusLine = "Starting…"
        // Stop and save the recording when the Mac goes to sleep.
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, case .recording = self.recording else { return }
                self.stopRecording()
            }
        }
        PermissionModel.shared.refresh()
        // Recovery setup is opt-in and changes later launches to code-first.
        // Do not make a competing Keychain call while awaiting the code.
        switch LibraryRecovery.configuration(in: Database.storageDirectory()) {
        case .present:
            startupLibraryPhase = .recoveryLocked
            statusLine = ""
            LaunchLog.log("Library recovery: waiting for user code")
            return
        case .unavailable:
            startupLibraryPhase = .recoveryLocked
            statusLine = ""
            recoveryUnlockProblem = "The local recovery copy could not be read. You can try the original key in macOS Keychain."
            LaunchLog.log("Library recovery file unavailable; no automatic fallback")
            return
        case .absent: break
        }
        LaunchLog.log("AppState init: warming database on a background thread")
        libraryOpenLane.async { [weak self] in
            let ready = Database.shared.isOpen
            let restorePending = !ready && FreshRestoreJournal.isPending(for: Database.storageDirectory())
            LaunchLog.log("Database warmup returned (open: \(ready))")
            DispatchQueue.main.async {
                guard let self else { return }
                self.startupLibraryPhase = self.startupLibraryPhase.didFinish(opened: ready)
                self.statusLine = ""
                if restorePending { self.recoveryUnlockProblem = BackupContents.Failure.restoreInterrupted.localizedDescription }
                if self.startupLibraryReady { self.didOpenLibrary() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.startupLibraryPhase == .opening else { return }
            LaunchLog.log("Database warmup still pending after 3s")
            self.startupLibraryPhase = self.startupLibraryPhase.deadlineElapsed()
            self.statusLine = ""
        }
    }

    func unlockRecoveryLibrary(code: String) {
        startRecovery(message: "Checking the code and encrypted library…",
                      failure: "CedarNotes could not verify the code and encrypted library. Nothing was replaced.",
                      key: { try? LibraryRecovery.unlock(code: code, in: Database.storageDirectory()) })
    }

    func tryOriginalKeychainForRecovery() {
        startRecovery(message: "Waiting for macOS Keychain. If a prompt appears, it is from macOS, not CedarNotes.",
                      failure: "The original Keychain key could not open this library. The library, recovery copy and Keychain item were not replaced.",
                      key: { DatabaseKey.readOriginalForRecovery(allowAuthenticationUI: true) })
    }

    private func startRecovery(message: String, failure: String, key: @escaping @Sendable () -> [UInt8]?) {
        guard !recoveryUnlockInProgress, startupLibraryPhase == .recoveryLocked || startupLibraryPhase == .unavailable else { return }
        recoveryUnlockInProgress = true
        recoveryUnlockProblem = nil
        recoveryProgressMessage = message
        libraryOpenLane.async { [weak self] in
            let ready = key().map { Database.shared.openRecoveredLibrary(using: $0) } == true
            LaunchLog.log(ready ? "Library recovery: unlocked" : "Library recovery: refused")
            DispatchQueue.main.async {
                guard let self else { return }
                self.recoveryUnlockInProgress = false
                self.recoveryProgressMessage = nil
                guard ready else {
                    self.recoveryUnlockProblem = failure
                    return
                }
                self.startupLibraryPhase = .ready
                self.didOpenLibrary()
            }
        }
    }

    private func didOpenLibrary() {
        reloadMeetings()
        startDetector()
        recoverAndBackfill()
        refreshLegacyEntitiesAfterLibraryOpen()
        FeatureLifecycle.start()
    }

    private func refreshLegacyEntitiesAfterLibraryOpen() {
        guard !CommandLine.arguments.contains(where: { $0.hasPrefix("--") }),
              !UserDefaults.standard.bool(forKey: "cedarnotes.entities.v2") else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled else { return }
            for m in Database.shared.meetings() {
                EntityExtractor.refresh(meetingId: m.id, title: m.title)
                await Task.yield()
            }
            UserDefaults.standard.set(true, forKey: "cedarnotes.entities.v2")
            self.reloadMeetings()
        }
    }

    private var backfillStarted = false

    /// Meetings that still need a (real) summary: finished, has a transcript, and
    /// either no summary or only the built-in basic one while a real model now works.
    static func needsSummary(_ m: Meeting, hasSegments: Bool, modelAvailable: Bool) -> Bool {
        guard m.status != "recording", hasSegments else { return false }
        if m.summary.isEmpty { return true }
        return Summarizer.isBasic(m.summary) && modelAvailable
    }

    /// Once per launch, after the database is open: (1) close out calls left in
    /// "recording" by a quit or crash, (2) write summaries for every finished call
    /// that has a transcript but no summary, one at a time.
    func recoverAndBackfill() {
        guard !backfillStarted else { return }
        backfillStarted = true
        Task { [weak self] in
            guard let self else { return }
            for m in Database.shared.meetings() where m.status == "recording" {
                if case let .recording(id, _, _) = self.recording, id == m.id { continue }
                if self.workingOnMeeting.contains(m.id) { continue }
                if RecordedAudioSource.supportsQuotePlayback(m.appName) {
                    let parts = AudioParts.parts(meetingId: m.id, in: Database.audioDirectory())
                    let frames = await Task.detached(priority: .utility) { () -> Int? in
                        guard QuoteAudioClock.intactSequence(parts.map(\.lastPathComponent), meetingID: m.id) else { return nil }
                        var frames = 0
                        for part in parts {
                            guard let n = try? EncryptedPhoneChunks.frameCount(AudioVault.phoneWAV(for: part)) else { return nil }
                            frames += n
                        }
                        return frames
                    }.value
                    let end = m.startedAt.addingTimeInterval(Double(frames ?? 0) / 16000)
                    Database.shared.setEnded(id: m.id, at: end)
                    self.captureNotices[m.id] = frames == nil
                        ? "Interrupted recording. Available audio was left untouched, but the full recording could not be verified."
                        : "Recovered encrypted audio after an interruption. The last unfinished part may be missing."
                    continue
                }
                // Recover existing standard capture audio only if it authenticates.
                let parts = AudioParts.parts(meetingId: m.id, in: Database.audioDirectory())
                let lastRow = Database.shared.segments(meetingId: m.id).map { $0.t }.max()
                let scan = await Task.detached(priority: .utility) {
                    InterruptedAudioRecovery.inspect(parts.map(\.lastPathComponent), meetingID: m.id) { i in
                        try? EncryptedPhoneChunks.frameCount(AudioVault.phoneWAV(for: parts[i]))
                    }
                }.value
                self.captureNotices[m.id] = scan.notice
                let fallback = DurationFix.endForUnfinished(started: m.startedAt, lastSegmentT: lastRow)
                // Verified frame count is only a lower bound, not proof of a complete recording.
                Database.shared.setEnded(id: m.id, at: max(fallback, m.startedAt.addingTimeInterval(Double(scan.verifiedFrames) / 16000)))
                let wav = Database.audioDirectory().appendingPathComponent("meeting-\(m.id).wav")
                if FileManager.default.fileExists(atPath: wav.path), !FileManager.default.fileExists(atPath: AudioVault.encryptedURL(for: wav).path) {
                    _ = AudioVault.encrypt(at: wav)
                }
                NSLog("CedarNotes: closed out unfinished recording \(m.id)")
            }
            // One-time repair of calls already saved with an absurd length.
            if !UserDefaults.standard.bool(forKey: "cedarnotes.duration.repair.v1") {
                for m in Database.shared.meetings() {
                    guard let e = m.endedAt, DurationFix.isAbsurd(started: m.startedAt, ended: e) else { continue }
                    let ts = Database.shared.segments(meetingId: m.id).map { $0.t }
                    guard let last = ts.max() else { continue }
                    Database.shared.setEnded(id: m.id, at: DurationFix.endForUnfinished(started: m.startedAt, lastSegmentT: last))
                }
                UserDefaults.standard.set(true, forKey: "cedarnotes.duration.repair.v1")
            }
            self.reloadMeetings()

            let modelAvailable = Summarizer.appleAvailabilityProblem() == nil
            let todo = Database.shared.meetings().filter {
                AppState.needsSummary($0, hasSegments: !Database.shared.segments(meetingId: $0.id).isEmpty, modelAvailable: modelAvailable)
            }
            for m in Database.shared.meetings() where m.status != "recording" && TitleMaker.isGeneric(m.title) {
                self.retitleIfGeneric(meetingId: m.id)
            }
            guard !todo.isEmpty else { return }
            for (i, m) in todo.enumerated() {
                if case .recording = self.recording { break }  // never compete with a live call
                self.workingOnMeeting.insert(m.id)
                self.statusLine = "Summarizing past calls (\(i + 1) of \(todo.count))…"
                let transcript = Database.shared.transcript(meetingId: m.id)
                if case .text(let summary) = await Summarizer.summarize(transcript: transcript, meetingId: m.id) {
                    Database.shared.setSummary(meetingId: m.id, summary: summary)
                    self.summaryErrors[m.id] = nil
                    EntityExtractor.refresh(meetingId: m.id, title: m.title)
                }
                self.workingOnMeeting.remove(m.id)
                self.reloadMeetings()
            }
            if self.statusLine.hasPrefix("Summarizing past calls") { self.statusLine = "" }
        }
    }

    func reloadMeetings() {
        meetings = Database.shared.meetings()
    }

    // MARK: - Re-transcribe saved audio

    /// True when this meeting has a recording on disk (plaintext while recording,
    /// encrypted at rest afterward).
    func hasAudio(meetingId: Int64) -> Bool {
        let wav = Database.audioDirectory().appendingPathComponent("meeting-\(meetingId).wav")
        if FileManager.default.fileExists(atPath: wav.path) { return true }
        return FileManager.default.fileExists(atPath: AudioVault.encryptedURL(for: wav).path)
    }

    /// Transcribe the saved recording into an empty transcript, on-device, then run
    /// the normal post steps (speaker split + summary). Saves calls whose live
    /// transcription failed (e.g. Dictation off during the call).
    func retranscribe(meetingId: Int64) {
        guard !workingOnMeeting.contains(meetingId) else { return }
        if let source = Database.shared.meetings().first(where: { $0.id == meetingId })?.appName,
           RecordedAudioSource.supportsQuotePlayback(source) {
            workingOnMeeting.insert(meetingId)
            Task { await processPhoneAudio(meetingID: meetingId) }
            return
        }
        workingOnMeeting.insert(meetingId)
        statusLine = "Transcribing the saved audio on-device…"
        Task {
            defer {
                workingOnMeeting.remove(meetingId)
                reloadMeetings()
            }
            let wavURL = Database.audioDirectory().appendingPathComponent("meeting-\(meetingId).wav")
            guard let plainURL = AudioVault.plaintextURL(for: wavURL) else {
                statusLine = "No audio found for this meeting."
                return
            }
            defer { AudioVault.removeTemp(plainURL) }
            switch await OfflineTranscriber.transcribe(meetingId: meetingId, audioURL: plainURL) {
            case .segmentsAdded(let n):
                statusLine = "Transcribed \(n) segments; splitting speakers and summarizing…"
            case .unavailable(let reason):
                statusLine = reason
                return
            }
            await postProcess(meetingId: meetingId)
            statusLine = ""
        }
    }

    // MARK: - Mid-call Ask

    /// Answer a question from the transcript so far, on-device (Apple Intelligence
    /// or Ollama). Works both during and after the meeting.
    func ask(meetingId: Int64, question: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        var list = qas[meetingId] ?? []
        list.append(MeetingQA(question: q, answer: "", engine: nil, pending: true))
        qas[meetingId] = list
        let transcript = transcriptForAsk(meetingId: meetingId)
        Task {
            let outcome = await AskEngine.answer(question: q, transcript: transcript)
            guard var list = self.qas[meetingId],
                  let idx = list.lastIndex(where: { $0.question == q && $0.pending }) else { return }
            switch outcome {
            case .text(let text, let engine):
                list[idx].answer = text
                list[idx].engine = engine
            case .unavailable(let reason):
                list[idx].answer = reason
                list[idx].engine = nil
            }
            list[idx].pending = false
            self.qas[meetingId] = list
        }
    }

    private func transcriptForAsk(meetingId: Int64) -> String {
        var entries = Database.shared.segments(meetingId: meetingId).map {
            AskTranscript.Entry(channel: $0.channel, t: $0.t, text: $0.text)
        }
        if case let .recording(id, _, _) = recording, id == meetingId {
            if !liveYou.isEmpty {
                entries.append(AskTranscript.Entry(channel: "You", t: nil, text: liveYou + " (still speaking)"))
            }
            if !liveOthers.isEmpty {
                entries.append(AskTranscript.Entry(channel: "Others", t: nil, text: liveOthers + " (still speaking)"))
            }
        }
        return AskTranscript.build(entries: entries)
    }

    // MARK: - Calendar

    /// Interactive Google sign-in (the user completes it in their browser).
    /// Works for any Google account; while the consent screen is in Testing mode
    /// the account must be a listed test user.
    func connectCalendar() {
        calendarStatus = "Opening Google sign-in in your browser…"
        Task {
            do {
                let account = try await GoogleCalendar.signIn()
                calendarStatus = "Connected \(account.id)"
                CalendarMonitor.shared.refreshAccounts()
                CalendarMonitor.shared.poll()
            } catch {
                calendarStatus = "Calendar sign-in did not complete: \(error.localizedDescription)"
            }
        }
    }

    func disconnectCalendar(accountID: String) {
        GoogleCalendar.remove(accountID: accountID)
        CalendarMonitor.shared.refreshAccounts()
    }

    /// Join & Record: open the call link (when the event has one) and start a
    /// manual recording titled after the event.
    func joinAndRecord(_ event: CalendarEvent) {
        if let url = event.joinURL { NSWorkspace.shared.open(url) }
        startRecording(appName: event.title, manual: true)
    }

    // MARK: - Recording control

    func startPhoneRecording() {
        guard startupLibraryReady, case .idle = recording, !finishingCapture, !libraryBackupInProgress else { return }
        guard let key = DatabaseKey.loadOrCreate() else {
            statusLine = "Speakerphone recording was not started: the encryption key is unavailable."
            return
        }
        recording = .starting
        statusLine = "Starting microphone-only speakerphone recording…"
        Task {
            guard await MicCapture.requestPermission() else {
                recording = .idle
                statusLine = "Allow CedarNotes under System Settings > Privacy & Security > Microphone."
                return
            }
            let started = Date()
            let activity = RecordingActivity(started: ProcessInfo.processInfo.systemUptime)
            guard let id = Database.shared.createAudioMeeting(title: MeetingTitle.make(appName: PhoneMeeting.source)) else {
                recording = .idle
                statusLine = "The app could not create a new speakerphone note. No audio was recorded."
                return
            }
            do {
                let capture = try PhoneCapture(meetingID: id, key: key, activity: activity)
                try capture.start()
                phoneCapture = capture
            } catch {
                Database.shared.deleteMeeting(id: id)
                recording = .idle
                statusLine = "Could not start the Mac microphone: \(error.localizedDescription)"
                return
            }
            manualSession = true
            noCaptureWarned = false
            recordingActivity = activity
            recording = .recording(meetingId: id, startedAt: started, appName: PhoneMeeting.source)
            CaptureController.shared.begin(meetingId: id, startedAt: started, allowSnapshots: false)
            startIdleTimer(meetingId: id)
            reloadMeetings()
            selectedMeetingId = id
            statusLine = "Recording speakerphone through the Mac microphone only"
        }
    }

    /// Start recording. `manual` means the user clicked start; auto-detect will not stop it.
    func startRecording(appName: String, manual: Bool, resumeMeetingId: Int64? = nil) {
        guard startupLibraryReady, case .idle = recording, !finishingCapture, !libraryBackupInProgress else { return }
        if let resumeMeetingId,
           Database.shared.meetings().first(where: { $0.id == resumeMeetingId }) .map({ RecordedAudioSource.supportsQuotePlayback($0.appName) }) ?? false {
            statusLine = "Start a new speakerphone recording to capture another call."
            return
        }
        // Encryption preflight: refuse to record audio we cannot protect,
        // and say so loudly BEFORE a word is captured. loadOrCreate also
        // creates the key on first run, so nil means a real Keychain error.
        guard let rawKey = DatabaseKey.loadOrCreate() else {
            NSLog("CedarNotes: WARNING audio key unavailable at record start; refusing to record unencrypted audio")
            statusLine = "WARNING: the audio encryption key is unavailable, so recording was NOT started (audio would be stored unencrypted). Quit and relaunch CedarNotes; if this persists, check Keychain Access."
            return
        }
        manualSession = manual
        recording = .starting
        statusLine = "Starting capture…"

        Task {
            guard await ensurePermissions() else {
                recording = .idle
                statusLine = "Permissions missing. See the setup guide (Screen Recording, Microphone, Speech Recognition)."
                return
            }
            // Calendar event title when one is happening now (or starting within
            // 15 minutes); otherwise a placeholder that gets a smart title after the call.
            let calEvent = CalendarMonitor.shared.actionableEvent(recordingTitle: nil)
            let title = calEvent?.title.isEmpty == false ? calEvent!.title : MeetingTitle.make(appName: appName)
            // Resume: keep recording into an existing note; transcript times continue from its start.
            let resumed = resumeMeetingId.flatMap { id in Database.shared.meetings().first { $0.id == id } }
            let meetingId: Int64
            let transcriptOrigin: Date
            if let r = resumed {
                meetingId = r.id
                transcriptOrigin = r.startedAt
                Database.shared.reopenMeeting(id: r.id)
                self.resumedMeetings.insert(r.id)
            } else {
                meetingId = Database.shared.createMeeting(appName: appName, title: title)
                transcriptOrigin = Date()
            }
            let startedAt = Date()
            let activity = RecordingActivity(started: ProcessInfo.processInfo.systemUptime)
            recordingActivity = activity
            noCaptureWarned = false
            // Remember who was invited so speaker names can be suggested later.
            if let event = CalendarMonitor.shared.actionableEvent(recordingTitle: nil), !event.attendees.isEmpty {
                UserDefaults.standard.set(event.attendees, forKey: "cedarnotes.attendees.\(meetingId)")
            }
            let audioURL = resumed == nil
                ? Database.audioDirectory().appendingPathComponent("meeting-\(meetingId).wav")
                : Database.audioDirectory().appendingPathComponent("meeting-\(meetingId)-part\(Int(startedAt.timeIntervalSince1970)).wav")

            let sys = SystemAudioCapture(converter: converter)
            let micCap = MicCapture(converter: converter)
            // Engine choice: SpeechAnalyzer (macOS 26+) manages its own on-device
            // model and does NOT need the Dictation system setting (Alex's
            // requirement, 2026-12-02). Module policy inside AnalyzerModule:
            // Apple's new SpeechTranscriber model where the hardware supports it,
            // DictationTranscriber otherwise - neither needs Dictation. Older macOS
            // falls back to the classic on-device recognizer, which does need
            // Dictation. Everything stays on-device.
            let youT: any LiveChannelTranscribing
            let othersT: any LiveChannelTranscribing
            var usingAnalyzer = false
            if #available(macOS 26.0, *) {
                NSLog("CedarNotes: live engine = SpeechAnalyzer (on-device, no Dictation setting needed)")
                youT = AnalyzerChannelTranscriber(channel: .you)
                othersT = AnalyzerChannelTranscriber(channel: .others)
                usingAnalyzer = true
            } else {
                NSLog("CedarNotes: live engine = SFSpeechRecognizer (on-device, needs Dictation)")
                youT = ChannelTranscriber(channel: .you)
                othersT = ChannelTranscriber(channel: .others)
            }
            youT.onStatus = { [weak self] msg in
                Task { @MainActor in self?.statusLine = msg }
            }
            youT.onFatalError = { [weak self] msg in
                Task { @MainActor in self?.statusLine = msg }
            }
            othersT.onFatalError = { [weak self] msg in
                Task { @MainActor in self?.statusLine = msg }
            }
            youT.onError = { msg in NSLog("CedarNotes: recognition error (You): \(msg)") }
            othersT.onError = { msg in NSLog("CedarNotes: recognition error (Others): \(msg)") }

            youT.onFinal = { [weak self] text, t in
                Task { @MainActor in
                    Database.shared.addSegment(meetingId: meetingId, t: t, channel: ChannelTranscriber.Channel.you.rawValue, text: LanguageStore.applyReplacements(text))
                    self?.liveYou = ""
                }
            }
            youT.onPartial = { [weak self] text in
                Task { @MainActor in self?.liveYou = text }
            }
            othersT.onFinal = { [weak self] text, t in
                Task { @MainActor in
                    Database.shared.addSegment(meetingId: meetingId, t: t, channel: ChannelTranscriber.Channel.others.rawValue, text: LanguageStore.applyReplacements(text))
                    self?.liveOthers = ""
                }
            }
            othersT.onPartial = { [weak self] text in
                Task { @MainActor in self?.liveOthers = text }
            }

            do {
                let key = SymmetricKey(data: rawKey)
                let writer = try EncryptedPhoneChunks(directory: audioURL.deletingLastPathComponent(), meeting: meetingId, stem: audioURL.deletingPathExtension().lastPathComponent) { plain in
                    guard let data = try AES.GCM.seal(plain, using: key).combined else { throw EncryptedPhoneChunks.Failure.emptyCiphertext }
                    return data
                }
                try await sys.start(writer: writer)
                try micCap.start()
            } catch {
                await sys.stop()
                Database.shared.setEnded(id: meetingId, at: Date())
                reloadMeetings()
                recordingActivity = nil
                recording = .idle
                statusLine = "Could not start capture: \(error.localizedDescription)"
                return
            }

            youT.start(meetingStart: transcriptOrigin)
            othersT.start(meetingStart: transcriptOrigin)
            // Capture: while paused, audio is not fed to transcription.
            sys.onBuffer = { buffer in
                guard !CapturePauseGate.shared.isPaused else { activity.clearPartialAudio(); return }
                if let data = buffer.floatChannelData?[0] {
                    activity.observe(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)), channel: .system, now: ProcessInfo.processInfo.systemUptime)
                }
                othersT.append(buffer)
            }
            micCap.onBuffer = { buffer in
                guard !CapturePauseGate.shared.isPaused else { activity.clearPartialAudio(); return }
                if let data = buffer.floatChannelData?[0] {
                    activity.observe(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)), channel: .mic, now: ProcessInfo.processInfo.systemUptime)
                }
                youT.append(buffer)
            }

            self.systemAudio = sys
            self.mic = micCap
            self.youTranscriber = youT
            self.othersTranscriber = othersT
            recording = .recording(meetingId: meetingId, startedAt: startedAt, appName: appName)
            CaptureController.shared.begin(meetingId: meetingId, startedAt: startedAt)
            startIdleTimer(meetingId: meetingId)
            // Real participant names from Zoom / Meet / Teams (Accessibility API).
            if !SpeakerTagger.trusted { SpeakerTagger.requestAccess() }
            let tagger = SpeakerTagger(start: startedAt)
            tagger.begin()
            self.speakerTagger = tagger
            statusLine = manual ? "Recording (manual)" : "Recording \(appName)"
            reloadMeetings()
            selectedMeetingId = meetingId  // bring the live transcript to the front

            // Watchdog: if a full minute passes with no finalized or partial text on
            // either channel, the speech engine is producing nothing - say so in the
            // window instead of leaving a silently empty transcript.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self else { return }
                if case let .recording(id, _, _) = self.recording, id == meetingId,
                   self.liveYou.isEmpty, self.liveOthers.isEmpty,
                   Database.shared.segments(meetingId: meetingId).isEmpty {
                    self.statusLine = usingAnalyzer
                        ? "Nothing has been transcribed yet. If this is the first recording, the on-device speech model may still be downloading. Audio is still being saved."
                        : "Nothing has been transcribed yet. Check that Dictation is on (System Settings > General > Keyboard > Dictation). Audio is still being saved."
                }
            }
        }
    }

    func stopRecording() {
        guard case let .recording(meetingId, _, _) = recording else { return }
        if let phoneCapture {
            finishPhoneRecording(meetingID: meetingId, capture: phoneCapture)
            return
        }
        finishingCapture = true
        recording = .idle
        statusLine = "Finishing up…"
        idleTimer?.invalidate()
        idleTimer = nil
        recordingActivity = nil
        CaptureController.shared.end()

        let tagger = speakerTagger
        speakerTagger = nil
        tagger?.end()
        let sys = systemAudio
        let micCap = mic
        let youT = youTranscriber
        let othersT = othersTranscriber
        systemAudio = nil
        mic = nil
        youTranscriber = nil
        othersTranscriber = nil
        manualSession = false
        liveYou = ""
        liveOthers = ""

        Task {
            micCap?.stop()
            await sys?.stop()
            // Signal end of audio, then give final recognition results a moment to land.
            youT?.endAudio()
            othersT?.endAudio()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            youT?.stop()
            othersT?.stop()
            Database.shared.endMeeting(id: meetingId)
            let saved = sys?.written
            if saved?.failed != false || sys?.alignmentReliable != true {
                skipAutomaticSpeakerSplit.insert(meetingId)
            }
            if saved?.failed == true {
                captureNotices[meetingId] = "The recording could not finish writing. Closed audio parts were kept encrypted."
            } else if saved?.committedParts == 0 {
                captureNotices[meetingId] = "No system audio was saved. Check that CedarNotes can record system audio."
            }
            finishingCapture = false
            reloadMeetings()
            statusLine = ""
            await postProcess(meetingId: meetingId, tagger: tagger)
        }
    }

    private func finishPhoneRecording(meetingID: Int64, capture: PhoneCapture) {
        finishingCapture = true
        recording = .idle
        phoneCapture = nil
        idleTimer?.invalidate()
        idleTimer = nil
        recordingActivity = nil
        manualSession = false
        statusLine = "Saving encrypted speakerphone audio…"
        Task {
            let stoppedAt = Date()
            let result = await capture.stop()
            CaptureController.shared.end()
            Database.shared.setEnded(id: meetingID, at: stoppedAt)
            finishingCapture = false
            reloadMeetings()
            guard result.committedParts > 0 else {
                statusLine = result.failed ? "No speakerphone audio could be saved. Check free disk space and try again." : "No microphone audio was captured."
                return
            }
            let warning = result.failed ? "Part of the recording could not be saved. The completed audio was kept encrypted. " : ""
            if result.failed { captureNotices[meetingID] = warning }
            await processPhoneAudio(meetingID: meetingID, statusPrefix: warning)
        }
    }

    private func processPhoneAudio(meetingID: Int64, statusPrefix: String = "") async {
        workingOnMeeting.insert(meetingID)
        defer { workingOnMeeting.remove(meetingID); reloadMeetings() }
        let parts = AudioParts.parts(meetingId: meetingID, in: Database.audioDirectory())
        let transcription = await PhoneMeeting.transcribe(meetingID: meetingID, encryptedParts: parts)
        if recording == .idle { statusLine = statusPrefix + transcription.message }
        if transcription.added > 0 { await postProcess(meetingId: meetingID) }
    }

    /// Summary + speaker split after a meeting ends.
    func postProcess(meetingId: Int64, tagger: SpeakerTagger? = nil) async {
        workingOnMeeting.insert(meetingId)
        defer {
            workingOnMeeting.remove(meetingId)
            reloadMeetings()
        }

        // Speaker split (only if the one-time diarization setup was run). The
        // recording is encrypted at rest: the splitter gets a temp plaintext
        // copy that is removed right after.
        let dedicatedAudio = Database.shared.meetings().first(where: { $0.id == meetingId })
            .map { RecordedAudioSource.supportsQuotePlayback($0.appName) } ?? false
        if !dedicatedAudio, SpeakerSplitter.isReady(), !resumedMeetings.contains(meetingId), !skipAutomaticSpeakerSplit.contains(meetingId) {
            let parts = AudioParts.parts(meetingId: meetingId, in: Database.audioDirectory())
            if QuoteAudioClock.intactSequence(parts.map(\.lastPathComponent), meetingID: meetingId) {
                do {
                    let joined = try await Task.detached(priority: .utility) {
                        try EncryptedPhoneChunks.joinedWAV(partCount: parts.count) { try AudioVault.phoneWAV(for: parts[$0]) }
                    }.value
                    try await AudioVault.withPhoneWAV(joined) { plain in
                        _ = try await SpeakerSplitter.split(meetingId: meetingId, audioURL: plain)
                    }
                } catch { NSLog("CedarNotes: local speaker split failed: \(error.localizedDescription)") }
            }
        }

        // Real names from the meeting app (Zoom / Meet / Teams), when readable.
        if let tagger {
            let tagged = SpeakerNaming.apply(meetingId: meetingId, samples: tagger.samples, participants: tagger.participants)
            NSLog("CedarNotes: speaker tags: app=%@ polls=%d samples=%d participants=%d renamed=%@ unresolved=%@ trusted=%d",
                  tagger.appSeen, tagger.polls, tagger.samples.count, tagger.participants.count,
                  "\(tagged.renamed)", "\(tagged.unresolved)", SpeakerTagger.trusted ? 1 : 0)
            if !SpeakerTagger.trusted {
                speakerTagNotice[meetingId] = "Names off: turn on CedarNotes in System Settings > Privacy & Security > Accessibility to name speakers from Zoom, Meet or Teams."
            } else if tagger.appSeen.isEmpty {
                speakerTagNotice[meetingId] = "No Zoom, Meet or Teams participant list was readable during this call, so remote speakers aren't named (Zoom/Teams need their desktop app; Meet needs Chrome)."
            } else if !tagged.unresolved.isEmpty {
                speakerTagNotice[meetingId] = "Couldn't tell who said some parts (\(tagged.unresolved.joined(separator: ", "))). Click a label to name it."
            } else {
                speakerTagNotice[meetingId] = nil
            }
            reloadMeetings()
        }

        // Summary
        let transcript = Database.shared.transcript(meetingId: meetingId)
        let outcome = await Summarizer.summarize(transcript: transcript, meetingId: meetingId)
        switch outcome {
        case .text(let summary):
            Database.shared.setSummary(meetingId: meetingId, summary: summary)
        case .unavailable(let reason):
            NSLog("CedarNotes: summary unavailable: \(reason)")
            summaryErrors[meetingId] = reason
            Database.shared.setSummary(meetingId: meetingId, summary: "")
        }

        retitleIfGeneric(meetingId: meetingId)
        FeatureLifecycle.meetingFinished(id: meetingId, allowAutomaticSharing: !dedicatedAudio)
        // People and companies mentioned (on-device NaturalLanguage)
        let title = Database.shared.meetings().first { $0.id == meetingId }?.title ?? ""
        EntityExtractor.refresh(meetingId: meetingId, title: title)
    }

    /// Give an app-generated title a topic-based one. Calendar and hand-set titles stay.
    func retitleIfGeneric(meetingId: Int64) {
        guard let m = Database.shared.meetings().first(where: { $0.id == meetingId }), TitleMaker.isGeneric(m.title) else { return }
        let transcript = Database.shared.transcript(meetingId: meetingId)
        let attendees = UserDefaults.standard.stringArray(forKey: "cedarnotes.attendees.\(meetingId)") ?? []
        if let t = TitleMaker.make(transcript: transcript, appName: m.appName, date: m.startedAt, attendees: attendees) {
            Database.shared.setTitle(meetingId: meetingId, title: t)
            reloadMeetings()
        }
    }

    func summarize(meetingId: Int64) {
        workingOnMeeting.insert(meetingId)
        Task {
            defer {
                workingOnMeeting.remove(meetingId)
                reloadMeetings()
            }
            let transcript = Database.shared.transcript(meetingId: meetingId)
            switch await Summarizer.summarize(transcript: transcript, meetingId: meetingId) {
            case .text(let summary):
                summaryErrors[meetingId] = nil
                Database.shared.setSummary(meetingId: meetingId, summary: summary)
            case .unavailable(let reason):
                NSLog("CedarNotes: manual summary unavailable: \(reason)")
                summaryErrors[meetingId] = reason
            }
        }
    }

    func attendeeSuggestions(meetingId: Int64) -> [String] {
        UserDefaults.standard.stringArray(forKey: "cedarnotes.attendees.\(meetingId)") ?? []
    }

    /// One-time download of the free on-device speaker-detection models, run
    /// from the app so nobody needs Terminal. Then splits this meeting.
    func setUpSpeakerDetection(thenSplit meetingId: Int64) {
        guard speakerSetupStatus.isEmpty || speakerSetupStatus.hasPrefix("Failed") else { return }
        speakerSetupStatus = "Setting up speaker detection (downloads about 100 MB, a few minutes)…"
        Task {
            let result = await SpeakerSplitter.runSetup()
            if result.ok {
                speakerSetupStatus = ""
                splitSpeakers(meetingId: meetingId)
            } else {
                speakerSetupStatus = "Failed: \(result.message)"
            }
        }
    }

    func splitSpeakers(meetingId: Int64) {
        if let source = Database.shared.meetings().first(where: { $0.id == meetingId })?.appName,
           RecordedAudioSource.supportsQuotePlayback(source) {
            speakerTagNotice[meetingId] = "This note keeps its existing speaker labels and edits. Its audio is processed only by the separate on-device workflow."
            return
        }
        workingOnMeeting.insert(meetingId)
        Task {
            defer {
                workingOnMeeting.remove(meetingId)
                reloadMeetings()
            }
            let audioURL = Database.audioDirectory().appendingPathComponent("meeting-\(meetingId).wav")
            if let plainURL = AudioVault.plaintextURL(for: audioURL) {
                defer { AudioVault.removeTemp(plainURL) }
                _ = try? await SpeakerSplitter.split(meetingId: meetingId, audioURL: plainURL)
            }
        }
    }

    func renameSpeaker(meetingId: Int64, from: String, to: String) {
        let trimmed = to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != from else { return }
        Database.shared.relabelSegments(meetingId: meetingId, from: from, to: trimmed)
        if Database.shared.meetings().first(where: { $0.id == meetingId }) .map({ !RecordedAudioSource.supportsQuotePlayback($0.appName) }) ?? false {
            VoiceMemory.enroll(meetingId: meetingId, label: from, name: trimmed)
        }
        reloadMeetings()
    }

    /// Moves the call to Trash (restorable for 30 days).
    func delete(meetingId: Int64) {
        Database.shared.setDeleted(id: meetingId, at: Date())
        if selectedMeetingId == meetingId { selectedMeetingId = nil }
        reloadMeetings()
    }

    /// Permanent delete of a call and everything stored for it.
    func eraseCall(meetingId: Int64) {
        if selectedMeetingId == meetingId { selectedMeetingId = nil }
        CallEraser.erase(id: meetingId)
        Commitments.scheduleNudges()
        reloadMeetings()
    }

    func deletePermanently(meetingId: Int64) {
        Database.shared.deleteMeeting(id: meetingId)
        for audioURL in AudioParts.parts(meetingId: meetingId, in: Database.audioDirectory()) {
            AudioVault.deleteAudio(for: audioURL)
        }
        reloadMeetings()
    }

    var canBackUpLibrary: Bool {
        startupLibraryReady && recording == .idle && !finishingCapture && !libraryBackupInProgress && workingOnMeeting.isEmpty
    }
    func takeLibraryBackupLock() -> Bool {
        guard canBackUpLibrary else { return false }
        libraryBackupInProgress = true
        return true
    }
    func releaseLibraryBackupLock() { libraryBackupInProgress = false }

    func importAudio(_ url: URL) {
        guard startupLibraryReady, recording == .idle, !finishingCapture, !libraryBackupInProgress else {
            importStatus = "Finish recording before importing audio."
            return
        }
        guard let key = DatabaseKey.loadOrCreate() else { importStatus = "The encryption key is unavailable. Nothing was imported."; return }
        let title = url.deletingPathExtension().lastPathComponent
        let started = Date()
        guard let id = Database.shared.createAudioMeeting(title: title, source: RecordedAudioSource.imported) else {
            importStatus = "Could not create a note. Nothing was imported."
            return
        }
        workingOnMeeting.insert(id)
        importStatus = "Importing and encrypting audio…"
        Task {
            do {
                let duration = try await AudioImport.copy(from: url, meetingID: id, key: key, directory: Database.audioDirectory())
                Database.shared.setEnded(id: id, at: started.addingTimeInterval(duration))
                importStatus = "Audio imported and encrypted. Transcribing on-device…"
                reloadMeetings()
                selectedMeetingId = id
                await processPhoneAudio(meetingID: id)
                importStatus = "Imported audio saved on this Mac."
            } catch {
                for part in AudioParts.parts(meetingId: id, in: Database.audioDirectory()) { AudioVault.deleteAudio(for: part) }
                Database.shared.deleteMeeting(id: id)
                workingOnMeeting.remove(id)
                reloadMeetings()
                importStatus = "Could not import this audio. The original file was not changed."
            }
        }
    }

    // MARK: - Import (old Granola / Zoom notes)

    func importNotes(urls: [URL]) {
        importStatus = "Importing…"
        let imported = NotesImporter.collect(from: urls)
        var added = 0
        var skipped = 0
        for meeting in imported {
            if Database.shared.meetingExists(title: meeting.title, startedAt: meeting.date) {
                skipped += 1
                continue
            }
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
        if imported.isEmpty {
            importStatus = "No importable notes found there."
        } else {
            var parts = ["Imported \(added) \(added == 1 ? "meeting" : "meetings")"]
            if skipped > 0 { parts.append("\(skipped) already in library") }
            importStatus = parts.joined(separator: ", ")
        }
        reloadMeetings()
    }

    func importGranolaCache() {
        if let url = NotesImporter.defaultGranolaCacheURL { importNotes(urls: [url]) }
    }

    func importZoomFolder() {
        if let url = NotesImporter.defaultZoomFolderURL { importNotes(urls: [url]) }
    }

    // MARK: - Export (open formats, for moving to another service)

    func exportAll(to directory: URL) {
        importStatus = "Exporting…"
        let all = Database.shared.meetings()
        var written = 0
        var exportMeetings: [ExportMeeting] = []
        do {
            let folder = directory.appendingPathComponent("CedarNotes export", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for meeting in all {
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
                let markdown = NotesExporter.markdown(export)
                let file = folder.appendingPathComponent(NotesExporter.filename(export))
                try markdown.write(to: file, atomically: true, encoding: .utf8)
                written += 1
            }
            let jsonData = try NotesExporter.jsonDocument(exportMeetings)
            try jsonData.write(to: folder.appendingPathComponent("cedar-notes-export.json"))
            importStatus = "Exported \(written) \(written == 1 ? "meeting" : "meetings") to \(folder.path)"
        } catch {
            importStatus = "Export failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Permissions

    private func ensurePermissions() async -> Bool {
        if permissionsChecked { return true }
        let screenOK = await SystemAudioCapture.requestPermission()
        guard screenOK else { return false }
        let micOK = await MicCapture.requestPermission()
        guard micOK else { return false }
        let speech = await ChannelTranscriber.requestAuthorization()
        guard speech == .authorized else { return false }
        permissionsChecked = true
        return true
    }

    private func startIdleTimer(meetingId: Int64) {
        idleTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkRecordingActivity(meetingId: meetingId) }
        }
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    private func checkRecordingActivity(meetingId: Int64) {
        guard case let .recording(id, _, _) = recording, id == meetingId,
              let activity = recordingActivity?.snapshot() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if AutoStopPolicy.shouldStopForQuiet(since: activity.lastActivity ?? activity.started, now: now) {
            stopRecording()
            return
        }
        if phoneCapture?.reportedFailure == true || systemAudio?.diskWriteFailed == true {
            captureNotices[id] = "Audio writing stopped. Saving any completed encrypted audio."
            stopRecording()
            return
        }
        if !CapturePauseGate.shared.isPaused,
           AutoStopPolicy.shouldWarnNoCapture(startedAt: activity.started, heardAudio: activity.lastActivity != nil, now: now, alreadyWarned: noCaptureWarned) {
            noCaptureWarned = true
            statusLine = "No audio heard yet. Check your microphone and recording permissions."
            NSSound.beep()
        }
    }

    // MARK: - Auto detection

    private func startDetector() {
        detectorTimer?.invalidate()
        detectorTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            // CoreAudio/workspace queries can stall; never run them on main.
            DispatchQueue.global(qos: .utility).async {
                let detection = MeetingDetector.check()
                Task { @MainActor in self?.applyDetection(detection) }
            }
        }
    }

    private func applyDetection(_ detection: MeetingDetector.Detection) {
        guard autoDetect else { return }
        if recording == .idle, detection.active, AppMute.isMuted(detection.appName) { return }
        switch recording {
        case .idle:
            if detection.active {
                candidateStreak += 1
                silenceStreak = 0
                inactiveStreak = 0
                // ~10 seconds of sustained call activity before acting.
                if candidateStreak >= 2 {
                    switch decideOnDetectedCall(askFirst: askBeforeRecording,
                                                declinedThisCall: declinedThisCall,
                                                promptShowing: StartPrompt.shared.isShowing) {
                    case .autoStart:
                        candidateStreak = 0
                        startRecording(appName: detection.appName, manual: false)
                    case .showPrompt:
                        PermissionModel.shared.refresh()
                        let app = detection.appName
                        StartPrompt.shared.show(
                            appName: app,
                            onStart: { [weak self] in
                                guard let self else { return }
                                self.candidateStreak = 0
                                self.startRecording(appName: app, manual: false)
                            },
                            onDecline: { [weak self] in self?.declinedThisCall = true }
                        )
                    case .wait:
                        break
                    }
                }
            } else {
                candidateStreak = 0
                inactiveStreak += 1
                // Call is over (about 15 seconds quiet): drop any open prompt and
                // allow a prompt for the next call.
                if inactiveStreak >= 3 {
                    declinedThisCall = false
                    StartPrompt.shared.close()
                }
            }
        case .recording:
            StartPrompt.shared.close()
            declinedThisCall = false
            guard !manualSession else { return }
            if detection.active {
                silenceStreak = 0
            } else {
                silenceStreak += 1
                // ~30 seconds after the call ends, stop automatically.
                if silenceStreak >= 6 {
                    silenceStreak = 0
                    stopRecording()
                }
            }
        case .starting:
            break
        }
    }
}

enum MeetingTitle {
    static func make(appName: String) -> String {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short)
        return appName.isEmpty ? "Meeting \(stamp)" : "\(appName) call, \(stamp)"
    }
}
