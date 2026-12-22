import SwiftUI

struct MeetingDetailView: View {
    @EnvironmentObject private var state: AppState
    let meeting: Meeting

    @State private var segments: [Segment] = []
    @State private var peopleEntities: [String] = []
    @State private var orgEntities: [String] = []
    @State private var renameFrom: String?
    @State private var renameTo: String = ""
    @State private var copied = false
    @State private var reliableAudioRows: Set<Int64> = []
    @StateObject private var quotePlayer = AudioPlayer()
    @State private var anonymousLabels: [Int64: String] = [:]
    @State private var anonymousPreviewMessage = ""
    @State private var anonymousPreviewTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    // The feature sections (notes, chat, folders...) scroll with the
                    // transcript, so a small window can always reach the top.
                    headerExtras
                    FeatureDetailSections(meeting: meeting)
                    if let notice = state.captureNotices[meeting.id] {
                        Label(notice, systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20).padding(.vertical, 6)
                    }
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(segments) { segment in
                            TranscriptRow(segment: segment, previewSpeaker: segment.channel == "Others" ? anonymousLabels[segment.id] : nil,
                                          playQuote: reliableAudioRows.contains(segment.id) ? {
                                quotePlayer.playAt(meetingID: meeting.id, seconds: segment.t)
                            } : nil)
                        }
                        if meeting.id == currentRecordingId {
                            if !state.liveYou.isEmpty {
                                TranscriptRow(channel: "You", t: nil, text: state.liveYou, live: true)
                            }
                            if !state.liveOthers.isEmpty {
                                TranscriptRow(channel: "Others", t: nil, text: state.liveOthers, live: true)
                            }
                        }
                        if segments.isEmpty && meeting.id != currentRecordingId {
                            VStack(spacing: 10) {
                                Text("No transcript captured for this meeting.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                if state.hasAudio(meetingId: meeting.id) {
                                    Button {
                                        state.retranscribe(meetingId: meeting.id)
                                    } label: {
                                        Label("Transcribe the saved audio", systemImage: "waveform")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(CedarTheme.accent)
                                    .disabled(processing)
                                    Text("On-device, from the recording saved on this Mac.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if processing {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("Working…")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 40)
                        }
                        Color.clear.frame(height: 1).id("transcript-bottom")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                }
                // Follow the live transcript only while this call is being recorded.
                // On a finished call, jumping to the bottom made scrolling back up
                // fight the lazy layout (an endless scroll).
                .onChange(of: segments.count) { _, _ in
                    if meeting.id == currentRecordingId { proxy.scrollTo("transcript-bottom", anchor: .bottom) }
                }
                .onChange(of: state.liveYou) { _, _ in
                    if meeting.id == currentRecordingId { proxy.scrollTo("transcript-bottom", anchor: .bottom) }
                }
                .onChange(of: state.liveOthers) { _, _ in
                    if meeting.id == currentRecordingId { proxy.scrollTo("transcript-bottom", anchor: .bottom) }
                }
            }
            if quotePlayer.quoteStatus != nil || quotePlayer.playing != nil {
                HStack(spacing: 8) {
                    Text(quotePlayer.quoteStatus ?? "Playing quote audio")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("quotePlaybackStatus")
                    Spacer()
                    Button(quotePlayer.playing != nil ? "Stop" : "Dismiss", action: quotePlayer.stop)
                        .controlSize(.small)
                }
                .padding(.horizontal, 20).padding(.vertical, 5)
            }
            Divider()
            askSection
        }
        .onExitCommand { if meeting.id != currentRecordingId { leaveNote() } }
        .onAppear(perform: reload)
        .onDisappear {
            quotePlayer.stop()
            anonymousPreviewTask?.cancel()
            anonymousPreviewTask = nil
        }
        .onChange(of: processing) { _, _ in reload() }
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in
            if meeting.id == currentRecordingId || state.workingOnMeeting.contains(meeting.id) {
                reload()
            }
        }
        .alert("Rename \(renameFrom ?? "")", isPresented: renameAlertPresented) {
            TextField("Name", text: $renameTo)
            Button("Rename") {
                if let from = renameFrom {
                    state.renameSpeaker(meetingId: meeting.id, from: from, to: renameTo)
                    reload()
                }
                renameFrom = nil
                renameTo = ""
            }
            ForEach(Array(state.attendeeSuggestions(meetingId: meeting.id).prefix(6)), id: \.self) { name in
                Button("Use \(name)") {
                    if let from = renameFrom {
                        state.renameSpeaker(meetingId: meeting.id, from: from, to: name)
                        reload()
                    }
                    renameFrom = nil
                    renameTo = ""
                }
            }
            Button("Cancel", role: .cancel) {
                renameFrom = nil
                renameTo = ""
            }
        } message: {
            Text("Applies to this meeting's transcript.")
        }
    }

    private func previewAnonymousSpeakers() {
        guard anonymousPreviewTask == nil else { return }
        let id = meeting.id
        let original = segments
        anonymousLabels = [:]
        anonymousPreviewMessage = "Checking saved system audio on this Mac…"
        anonymousPreviewTask = Task { @MainActor in
            let outcome = await AnonymousSpeakerPreview.run(meetingID: id, segments: original)
            guard !Task.isCancelled else { return }
            anonymousPreviewTask = nil
            let now = Database.shared.segments(meetingId: id)
            let textByID = Dictionary(now.filter { $0.channel == "Others" }.map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
            anonymousLabels = outcome.labels.filter { entry in
                original.first(where: { $0.id == entry.key })?.text == textByID[entry.key] && textByID[entry.key] != nil
            }
            anonymousPreviewMessage = outcome.message
        }
    }

    private func leaveNote() {
        FeatureNav.shared.route = nil
        state.selectedMeetingId = nil
    }

    private var currentRecordingId: Int64? {
        if case let .recording(id, _, _) = state.recording { return id }
        return nil
    }

    private var renameAlertPresented: Binding<Bool> {
        Binding(
            get: { renameFrom != nil },
            set: { if !$0 { renameFrom = nil } }
        )
    }

    private var speakers: [String] {
        var seen: [String] = []
        for segment in segments where !seen.contains(segment.channel) {
            seen.append(segment.channel)
        }
        return seen
    }

    private var processing: Bool {
        state.workingOnMeeting.contains(meeting.id)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            // A way out that never depends on the sidebar being visible.
            if meeting.id != currentRecordingId {
                Button {
                    leaveNote()
                } label: {
                    Label("All calls", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.escape, modifiers: [])
                .help("Back to the list of calls (Esc)")
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    headerIdentity.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    headerActions.labelStyle(.titleAndIcon)
                        .fixedSize(horizontal: true, vertical: false)
                }

                VStack(alignment: .leading, spacing: 8) {
                    headerIdentity
                    ViewThatFits(in: .horizontal) {
                        headerActions.labelStyle(.titleAndIcon)
                            .fixedSize(horizontal: true, vertical: false)
                        headerActions.labelStyle(.iconOnly)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var headerIdentity: some View {
        HStack(alignment: .top, spacing: 12) {
            AppBubble(appName: meeting.appName, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(meeting.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(headerMetadata)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var headerMetadata: String {
        var pieces = [meeting.startedAt.formatted(date: .abbreviated, time: .shortened)]
        if let duration = meeting.durationText { pieces.append(duration) }
        if !meeting.appName.isEmpty && meeting.appName != "Manual" { pieces.append(meeting.appName) }
        return pieces.joined(separator: " · ")
    }

    private var headerActions: some View {
        HStack(spacing: 8) {
        if meeting.status == "recording" {
            StatusPill(text: "Recording", color: .red, pulsing: true)
        } else if processing {
            StatusPill(text: "Processing", color: CedarTheme.accent, pulsing: true)
        }

        if meeting.status == "done", currentRecordingId == nil, !RecordedAudioSource.supportsQuotePlayback(meeting.appName), let mins = meeting.durationMinutesForSplit, mins >= 10 {
            Menu {
                ForEach(SplitChoices.minutes(total: mins), id: \.self) { m in
                    Button("After \(m) min") {
                        if let newId = Database.shared.splitMeeting(id: meeting.id, at: Double(m) * 60) {
                            state.reloadMeetings()
                            state.summarize(meetingId: meeting.id)
                            state.summarize(meetingId: newId)
                        }
                    }
                }
            } label: {
                Label("Split", systemImage: "scissors")
            }
            .controlSize(.small)
            .help("Two calls recorded as one? Split them at a time.")
        }
        if meeting.status == "done", currentRecordingId == nil, !RecordedAudioSource.supportsQuotePlayback(meeting.appName) {
            Button {
                state.startRecording(appName: meeting.appName, manual: true, resumeMeetingId: meeting.id)
            } label: {
                Label("Resume", systemImage: "record.circle")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Keep recording into this same note")
        }

        Button {
            copyTranscript()
        } label: {
            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Copy the full transcript")

        Button(role: .destructive) {
            CallEraser.confirmAndErase(meeting, state: state)
        } label: {
            Label("Delete", systemImage: "trash")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Delete this call forever: transcript, notes, summary and audio")

        Menu {
            Button("Summarize again") { state.summarize(meetingId: meeting.id) }
            if SpeakerSplitter.isReady() {
                Button("Split speakers again") { state.splitSpeakers(meetingId: meeting.id) }
            }
            Divider()
            Button("Move to Trash", role: .destructive) { state.delete(meetingId: meeting.id) }
            Button("Delete forever…", role: .destructive) { CallEraser.confirmAndErase(meeting, state: state) }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 17))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 24)
        }
    }

    /// Everything under the title row (notices, speakers, summary). It lives INSIDE
    /// the scroll view: a long summary used to sit outside it, grow taller than the
    /// window and push the whole window layout off screen with no way to scroll.
    private var headerExtras: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let note = state.speakerTagNotice[meeting.id] {
                Text(note).font(.caption).foregroundStyle(.orange)
            }

            if meeting.status == "done", !RecordedAudioSource.supportsQuotePlayback(meeting.appName),
               SpeakerSplitter.isReady(), segments.contains(where: { $0.channel == "Others" }) {
                Button("Preview anonymous speakers", action: previewAnonymousSpeakers)
                    .disabled(processing || anonymousPreviewTask != nil || currentRecordingId != nil)
                    .accessibilityIdentifier("previewAnonymousSpeakers")
                if !anonymousPreviewMessage.isEmpty {
                    Text(anonymousPreviewMessage).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("anonymousSpeakerPreviewStatus")
                }
            }

            if meeting.status != "recording", !SpeakerSplitter.isReady(), segments.contains(where: { $0.channel == "Others" }) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Button("Set up speaker detection") { state.setUpSpeakerDetection(thenSplit: meeting.id) }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(!state.speakerSetupStatus.isEmpty && !state.speakerSetupStatus.hasPrefix("Failed"))
                        Text("Everyone else on the call shows as \"Others\" until this is set up. Free, runs on this Mac.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !state.speakerSetupStatus.isEmpty {
                        Text(state.speakerSetupStatus).font(.caption)
                            .foregroundStyle(state.speakerSetupStatus.hasPrefix("Failed") ? .red : .secondary)
                    }
                }
            }

            if !speakers.isEmpty {
                HStack(spacing: 6) {
                    ForEach(speakers, id: \.self) { speaker in
                        Button {
                            guard speaker != "You" else { return }
                            renameFrom = speaker
                            renameTo = ""
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(CedarTheme.speakerColor(speaker))
                                    .frame(width: 8, height: 8)
                                Text(speaker)
                                    .font(.caption.weight(.medium))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                CedarTheme.speakerColor(speaker).opacity(0.10),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .help(speaker == "You" ? "That's you" : "Click to rename this speaker")
                    }
                }
            }

            if !peopleEntities.isEmpty || !orgEntities.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if !peopleEntities.isEmpty {
                        Label("People: " + peopleEntities.joined(separator: ", "), systemImage: "person.fill")
                    }
                    if !orgEntities.isEmpty {
                        Label("Companies: " + orgEntities.joined(separator: ", "), systemImage: "building.2.fill")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }

            if !meeting.summary.isEmpty {
                summaryCard
            } else if meeting.status != "recording" && !segments.isEmpty {
                HStack(spacing: 8) {
                    if processing {
                        ProgressView().controlSize(.small)
                        Text("Summarizing on-device…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Button {
                            state.summarize(meetingId: meeting.id)
                        } label: {
                            Label("Summarize", systemImage: "sparkles")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(CedarTheme.accent)
                        Text("Runs on this Mac, nothing is uploaded.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let err = state.summaryErrors[meeting.id], !processing {
                        Text("Summary failed: \(err)")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("Summary", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(CedarTheme.accent)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(meeting.summary, forType: .string)
                } label: {
                    Label("Copy summary", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Text(meeting.summary)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if let err = state.summaryErrors[meeting.id] {
                Text("Last re-summarize failed: \(err)")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(13)
        .background(CedarTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(CedarTheme.accentEdge, lineWidth: 1)
        )
    }

    // MARK: - Ask (mid-call questions, on-device)

    @State private var askText = ""

    private var askItems: [MeetingQA] {
        state.qas[meeting.id] ?? []
    }

    private var askSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !askItems.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(askItems) { qa in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(qa.question)
                                    .font(.callout.weight(.semibold))
                                if qa.pending {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("Thinking on-device…")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                } else {
                                    Text(qa.answer)
                                        .font(.callout)
                                        .textSelection(.enabled)
                                    if let engine = qa.engine {
                                        Text("answered on-device by \(engine)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble")
                    .foregroundStyle(.secondary)
                TextField("Ask about this meeting…", text: $askText)
                    .textFieldStyle(.plain)
                    .onSubmit(submitAsk)
                if askItems.contains(where: { $0.pending }) {
                    ProgressView().controlSize(.small)
                }
                Button("Ask", action: submitAsk)
                    .controlSize(.small)
                    .disabled(askText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || askItems.contains(where: { $0.pending }))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func submitAsk() {
        let q = askText
        askText = ""
        state.ask(meetingId: meeting.id, question: q)
    }

    private func reload() {
        reliableAudioRows = RecordedAudioSource.supportsQuotePlayback(meeting.appName)
            ? Database.shared.reliableAudioSegmentIDs(meetingID: meeting.id) : []
        segments = Database.shared.segments(meetingId: meeting.id)
        let found = Database.shared.entities(meetingId: meeting.id)
        peopleEntities = found.people
        orgEntities = found.organizations
    }

    private func copyTranscript() {
        let text = Database.shared.transcript(meetingId: meeting.id)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            copied = false
        }
    }
}

private struct TranscriptRow: View {
    let channel: String
    let t: TimeInterval?
    let text: String
    var live: Bool = false
    var playQuote: (() -> Void)?
    var previewSpeaker: String?

    init(segment: Segment, previewSpeaker: String? = nil, playQuote: (() -> Void)? = nil) {
        self.channel = segment.channel
        self.t = segment.t
        self.text = segment.text
        self.live = false
        self.playQuote = playQuote
        self.previewSpeaker = previewSpeaker
    }

    init(channel: String, t: TimeInterval?, text: String, live: Bool) {
        self.channel = channel
        self.t = t
        self.text = text
        self.live = live
        self.playQuote = nil
        self.previewSpeaker = nil
    }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            SpeakerAvatar(name: channel)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(channel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(CedarTheme.speakerColor(channel))
                    if let previewSpeaker {
                        Text("Preview: \(previewSpeaker)").font(.caption2).foregroundStyle(.secondary)
                    }
                    if let t, let playQuote {
                        Button(action: playQuote) { Label(Database.formatClock(t), systemImage: "play.circle") }
                            .buttonStyle(.plain)
                            .font(.caption2)
                            .accessibilityLabel("Play audio from \(Database.formatClock(t))")
                    } else if let t {
                        Text(Database.formatClock(t))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    if live {
                        Text("live")
                            .font(.caption2.italic())
                            .foregroundStyle(.secondary)
                    }
                }
                Text(text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .opacity(live ? 0.6 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 5)
    }
}
