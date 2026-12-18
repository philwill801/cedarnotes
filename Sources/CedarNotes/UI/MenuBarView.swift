import SwiftUI
import AppKit

/// Rich popover shown from the menu bar (window style).
struct MenuBarView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var calendar = CalendarMonitor.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 12)

            recordButton
                .padding(.bottom, 10)

            if case let .recording(meetingId, startedAt, appName) = state.recording {
                Button {
                    openLiveMeeting(meetingId)
                } label: {
                    liveCard(startedAt: startedAt, appName: appName)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, 10)
                .help("Open the live transcript")
            } else if let message = state.startupLibraryPhase.notice ?? (state.statusLine.isEmpty ? nil : state.statusLine) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 10)
            }

            calendarSection
                .padding(.bottom, 10)

            if !state.meetings.isEmpty {
                Text("RECENT")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 5)
                ForEach(state.meetings.prefix(3)) { meeting in
                    Button {
                        state.selectedMeetingId = meeting.id
                        openMainWindow()
                    } label: {
                        HStack(spacing: 9) {
                            AppBubble(appName: meeting.appName, size: 26)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(meeting.title)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Text(meeting.startedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            if meeting.status == "recording" {
                                Circle().fill(.red).frame(width: 7, height: 7)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 3)
                }
                Divider().padding(.vertical, 8)
            } else {
                Divider().padding(.vertical, 8)
            }

            HStack {
                Toggle("Auto-detect meetings", isOn: $state.autoDetect)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Spacer()
            }
            HStack {
                Toggle("Ask before recording a detected call", isOn: $state.askBeforeRecording)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .disabled(!state.autoDetect)
                Spacer()
            }


            Divider().padding(.bottom, 6)
            PermissionStrip()
                .padding(.bottom, 6)
            UpdateStrip()
                .padding(.bottom, 8)

            HStack {
                Button("Open CedarNotes") {
                    openMainWindow()
                }
                .controlSize(.small)
                Button("About") {
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.orderFrontStandardAboutPanel(nil)
                }
                .controlSize(.small)
                Spacer()
                Button("Quit") {
                    NSApp.terminate(nil)
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 330)
    }

    private var header: some View {
        HStack(spacing: 9) {
            AppIconMark(size: 26)
            Text("CedarNotes")
                .font(.headline)
            Spacer()
            switch state.recording {
            case .idle:
                StatusPill(text: state.startupLibraryPhase.pill,
                           color: state.startupLibraryReady ? CedarTheme.accent : .orange)
            case .starting:
                StatusPill(text: "Starting", color: .orange, pulsing: true)
            case .recording(let meetingId, _, _):
                Button {
                    openLiveMeeting(meetingId)
                } label: {
                    StatusPill(text: "Recording", color: .red, pulsing: true)
                }
                .buttonStyle(.plain)
                .help("Open the live transcript")
            }
        }
    }

    private var recordButton: some View {
        Button {
            switch state.recording {
            case .idle:
                state.startRecording(appName: "Manual", manual: true)
            case .starting:
                break
            case .recording:
                state.stopRecording()
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: buttonSymbol)
                Text(buttonTitle)
                    .font(.callout.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .buttonStyle(.borderedProminent)
        .tint(buttonColor)
        .controlSize(.large)
        .disabled(!state.startupLibraryReady || state.recording == .starting)
    }

    private var buttonSymbol: String {
        switch state.recording {
        case .idle: return "record.circle"
        case .starting: return "ellipsis"
        case .recording: return "stop.fill"
        }
    }

    private var buttonTitle: String {
        switch state.recording {
        case .idle: return "Start Recording"
        case .starting: return "Starting…"
        case .recording: return "Stop Recording"
        }
    }

    private var buttonColor: Color {
        switch state.recording {
        case .idle: return CedarTheme.accent
        case .starting: return .gray
        case .recording: return .red
        }
    }

    private func liveCard(startedAt: Date, appName: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(appName.isEmpty || appName == "Manual" ? "Manual recording" : appName)
                    .font(.caption.weight(.semibold))
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Database.formatClock(context.date.timeIntervalSince(startedAt)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            let live = latestLiveText
            if !live.isEmpty {
                Text(live)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.red.opacity(0.25), lineWidth: 1)
        )
    }

    private var latestLiveText: String {
        if !state.liveOthers.isEmpty { return state.liveOthers }
        return state.liveYou
    }

    /// Calendar: Join & Record for an imminent event, or the connect affordance
    /// when no Google account is linked yet.
    @ViewBuilder private var calendarSection: some View {
        if case .idle = state.recording {
            if let event = calendar.actionableEvent(recordingTitle: nil) {
                Button {
                    state.joinAndRecord(event)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: event.joinURL != nil ? "video.fill" : "calendar")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(event.joinURL != nil ? "Join & Record" : "Record meeting")
                                .font(.caption.weight(.semibold))
                            Text("\(event.title) · \(event.start.formatted(date: .omitted, time: .shortened))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .tint(CedarTheme.accent)
            } else if calendar.accounts.isEmpty {
                Button {
                    state.connectCalendar()
                } label: {
                    Label("Connect Google Calendar", systemImage: "calendar.badge.plus")
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
            }
            if !state.calendarStatus.isEmpty {
                Text(state.calendarStatus)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func openMainWindow() {
        (NSApp.delegate as? AppDelegate)?.showHostedWindow()
    }

    private func openLiveMeeting(_ meetingId: Int64) {
        state.selectedMeetingId = meetingId
        openMainWindow()
    }
}
