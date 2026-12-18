import SwiftUI
import UniformTypeIdentifiers
import AppKit

/// Do not instantiate database-backed views until the background warmup finishes.
struct LibraryStartupView: View {
    @EnvironmentObject private var state: AppState
    @State private var recoveryCode = ""

    var body: some View {
        if state.startupLibraryReady {
            ContentView()
        } else {
            VStack(spacing: 14) {
                AppIconMark(size: 40)
                if let notice = state.startupLibraryPhase.notice {
                    Text(notice)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("libraryStartupNotice")
                }
                if state.startupLibraryPhase == .recoveryLocked {
                    SecureField("CedarNotes recovery code", text: $recoveryCode)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 310)
                        .disabled(state.recoveryUnlockInProgress)
                        .accessibilityIdentifier("libraryRecoveryCode")
                    Button("Unlock library", action: unlockRecovery)
                        .disabled(state.recoveryUnlockInProgress || !LibraryRecovery.isValidCode(recoveryCode))
                        .accessibilityIdentifier("libraryRecoveryUnlock")
                }
                if state.startupLibraryPhase == .recoveryLocked || state.startupLibraryPhase == .unavailable {
                    Button(state.startupLibraryPhase == .recoveryLocked ? "Try macOS Keychain instead" : "Retry macOS Keychain") {
                        recoveryCode = ""
                        state.tryOriginalKeychainForRecovery()
                    }
                    .disabled(state.recoveryUnlockInProgress)
                    .accessibilityIdentifier("libraryRecoveryTryKeychain")
                    .help("For a lost recovery code. This asks macOS to read your original library key. Nothing is reset.")
                    if let progress = state.recoveryProgressMessage {
                        ProgressView().controlSize(.small)
                        Text(progress).font(.callout).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("libraryRecoveryProgress")
                    }
                    if let message = state.recoveryUnlockProblem {
                        Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .accessibilityIdentifier("libraryRecoveryError")
                    }
                }
                if FileManager.default.fileExists(atPath: Updater.previousAppURL.path) {
                    Button("Show Previous App") { UpdateMenu.shared.showPreviousApp() }
                        .accessibilityIdentifier("showPreviousCedarNotesApp")
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    private func unlockRecovery() {
        let submitted = recoveryCode
        recoveryCode = ""
        state.unlockRecoveryLibrary(code: submitted)
    }

}

struct ContentView: View {
    @EnvironmentObject private var state: AppState
    private var selection: Binding<Meeting.ID?> {
        Binding(get: { state.selectedMeetingId }, set: { state.selectedMeetingId = $0 })
    }
    @ObservedObject private var nav = FeatureNav.shared
    @ObservedObject private var library = LibraryState.shared
    @State private var query: String = ""
    @State private var hits: [SearchHit] = []
    @State private var searching = false
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
                .navigationSplitViewColumnWidth(min: 250, ideal: 285)
        } detail: {
            detail
        }
        .tint(CedarTheme.accent)
        // Leaving a note always brings the list of calls back.
        .onChange(of: state.selectedMeetingId) { _, new in if new == nil { columns = .all } }
        .onChange(of: query) { _, newValue in
            if newValue.isEmpty { hits = [] }
        }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            // Keep the live transcript fresh while recording.
            if case .recording = state.recording { state.reloadMeetings() }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        GeometryReader { geo in
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AppIconMark(size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("CedarNotes")
                        .font(.headline)
                    Text(sidebarStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if state.recording == .idle {
                    Button { state.startPhoneRecording() } label: {
                        Image(systemName: "phone.circle").font(.system(size: 22))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Record speakerphone")
                    .help("Record a speakerphone call using only this Mac's microphone")
                }
                sidebarRecordButton
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search every transcript", text: $query)
                    .textFieldStyle(.plain)
                    .onSubmit(runSearch)
                if searching {
                    ProgressView().controlSize(.small)
                }
                if !query.isEmpty {
                    Button { query = ""; hits = [] } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            Divider()

            CappedScroll(maxHeight: geo.size.height * 0.3) {
                FeatureSidebarLinks()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }

            List(selection: selection) {
                if !hits.isEmpty {
                    Section("Results for \"\(query)\"") {
                        ForEach(hits) { hit in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(hit.meetingTitle)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(hit.snippet)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            .padding(.vertical, 2)
                            .tag(hit.meetingId)
                        }
                    }
                } else {
                    ForEach(groupedMeetings, id: \.0) { section, meetings in
                        Section(section) {
                            ForEach(meetings) { meeting in
                                MeetingRow(meeting: meeting, busy: state.workingOnMeeting.contains(meeting.id))
                                    .tag(meeting.id)
                                    .contextMenu { LibraryContextMenu(meeting: meeting) }
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .frame(minHeight: 0)

            Divider()

            CappedScroll(maxHeight: geo.size.height * 0.2) {
            VStack(spacing: 0) {
            PermissionStrip()
                .padding(.horizontal, 12)
                .padding(.top, 8)
            UpdateStrip()
                .padding(.horizontal, 12)
                .padding(.top, 6)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Button { importViaPanel() } label: {
                        Label("Import…", systemImage: "square.and.arrow.down")
                    }
                    .controlSize(.small)
                    .help("Import old notes: Granola data, Zoom transcripts (.vtt), or markdown/text notes")

                    if NotesImporter.defaultGranolaCacheURL != nil {
                        Button("From Granola") { state.importGranolaCache() }
                            .controlSize(.small)
                            .help("Import meetings straight from Granola's data on this Mac")
                    }
                    if NotesImporter.defaultZoomFolderURL != nil {
                        Button("From Zoom") { state.importZoomFolder() }
                            .controlSize(.small)
                            .help("Scan ~/Documents/Zoom for transcripts")
                    }
                    Spacer(minLength: 4)
                    Button(action: importAudioViaPanel) { Image(systemName: "waveform.badge.plus") }
                        .accessibilityLabel("Import audio")
                        .help("Import and transcribe an audio file on this Mac")
                        .controlSize(.small)
                    Button { exportViaPanel() } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .controlSize(.small)
                    .help("Export every meeting as Markdown + JSON to a folder you choose")
                    .disabled(state.meetings.isEmpty)
                }
                if !state.importStatus.isEmpty {
                    Text(state.importStatus)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            }
            }
        }
        .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        .clipped()
        }
    }

    private func importViaPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Choose old call notes to import: a Granola cache-v3.json, Zoom .vtt transcripts, or markdown/text notes (or a folder of them)."
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            state.importNotes(urls: panel.urls)
        }
    }

    private func importAudioViaPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose an audio file. CedarNotes keeps an encrypted copy and transcribes it on this Mac."
        if panel.runModal() == .OK, let url = panel.url { state.importAudio(url) }
    }

    private func exportViaPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.message = "Choose where to save your exported notes (Markdown + JSON)."
        if panel.runModal() == .OK, let url = panel.url {
            state.exportAll(to: url)
        }
    }

    private var sidebarStatus: String {
        switch state.recording {
        case .idle: return state.statusLine.isEmpty ? "On-device and private" : state.statusLine
        case .starting: return "Starting…"
        case .recording(_, _, let appName):
            // During recording the sidebar shows the live status line so speech-engine
            // problems (e.g. Dictation off) are visible in the window, not just the menu bar.
            return state.statusLine.isEmpty ? "Recording \(appName)" : state.statusLine
        }
    }

    @ViewBuilder
    private var sidebarRecordButton: some View {
        switch state.recording {
        case .idle:
            Button {
                state.startRecording(appName: "Manual", manual: true)
            } label: {
                Image(systemName: "record.circle")
                    .font(.system(size: 22))
                    .foregroundStyle(CedarTheme.accent)
            }
            .buttonStyle(.plain)
            .help("Start recording")
        case .starting:
            ProgressView().controlSize(.regular)
        case .recording:
            Button {
                state.stopRecording()
            } label: {
                Image(systemName: "stop.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .help("Stop recording")
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if let route = nav.route {
            FeatureRoutePane(route: route)
        } else if let id = selection.wrappedValue, let meeting = state.meetings.first(where: { $0.id == id }) {
            MeetingDetailView(meeting: meeting)
                .id(meeting.id)
        } else if case let .recording(meetingId, _, _) = state.recording,
                  let meeting = state.meetings.first(where: { $0.id == meetingId }) {
            MeetingDetailView(meeting: meeting)
                .id(meeting.id)
        } else {
            WelcomeView()
        }
    }

    // MARK: - Grouping and search

    private var groupedMeetings: [(String, [Meeting])] {
        var groups: [(String, [Meeting])] = []
        for meeting in library.ordered(state.meetings) {
            let title = Self.dayTitle(meeting.startedAt)
            if let last = groups.last, last.0 == title {
                groups[groups.count - 1].1.append(meeting)
            } else {
                groups.append((title, [meeting]))
            }
        }
        return groups
    }

    private static func dayTitle(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    private func runSearch() {
        searching = true
        let q = query
        DispatchQueue.global().async {
            let results = Database.shared.search(q)
            DispatchQueue.main.async {
                hits = results
                searching = false
            }
        }
    }
}

private struct MeetingRow: View {
    let meeting: Meeting
    let busy: Bool

    var body: some View {
        HStack(spacing: 10) {
            AppBubble(appName: meeting.appName, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(meeting.startedAt.formatted(date: .omitted, time: .shortened))
                    if let duration = meeting.durationText {
                        Text("· \(duration)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if meeting.status == "recording" {
                Circle().fill(.red).frame(width: 8, height: 8)
            } else if busy {
                ProgressView().controlSize(.mini)
            }
        }
        .padding(.vertical, 3)
    }
}

/// Drawn app icon (matches the bundled .icns) for in-app branding.
struct AppIconMark: View {
    var size: CGFloat = 30

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [Color(red: 0.11, green: 0.36, blue: 0.23), Color(red: 0.20, green: 0.55, blue: 0.35)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: "waveform")
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            )
    }
}

/// First-run / nothing-selected screen.
private struct WelcomeView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            AppIconMark(size: 72)
                .padding(.bottom, 18)
            Text("Welcome to CedarNotes")
                .font(.title.weight(.semibold))
                .padding(.bottom, 6)
            Text("Listens to your calls on this Mac, transcribes on-device,\nlabels who said what, and keeps everything searchable.\nNothing ever leaves this Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.bottom, 26)

            VStack(alignment: .leading, spacing: 14) {
                WelcomeStep(number: 1, title: "Join a call", detail: "Zoom, Meet, Teams, anything. CedarNotes notices and starts on its own.")
                WelcomeStep(number: 2, title: "Approve the prompts", detail: "macOS may ask separately for screen audio, microphone, and speech recognition.")
                WelcomeStep(number: 3, title: "Find it all here", detail: "Transcripts, per-speaker labels, summaries, and full-text search.")
            }
            .padding(.bottom, 26)

            Button {
                state.startRecording(appName: "Manual", manual: true)
            } label: {
                Label("Start recording now", systemImage: "record.circle")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
            }
            .buttonStyle(.borderedProminent)
            .tint(CedarTheme.accent)
            .controlSize(.large)
            Button { state.startPhoneRecording() } label: {
                Label("Record speakerphone", systemImage: "phone.circle")
            }
            .padding(.top, 8)
            .help("Uses only this Mac's microphone")
            .disabled(state.recording != .idle)


            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct WelcomeStep: View {
    let number: Int
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.callout.weight(.bold))
                .foregroundStyle(CedarTheme.accent)
                .frame(width: 24, height: 24)
                .background(CedarTheme.accentSoft, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: 380, alignment: .leading)
    }
}

extension Meeting {
    var durationText: String? {
        guard let endedAt else { return nil }
        let seconds = max(0, Int(endedAt.timeIntervalSince(startedAt)))
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        return "\(seconds / 3600)h \((seconds % 3600) / 60)m"
    }
}
