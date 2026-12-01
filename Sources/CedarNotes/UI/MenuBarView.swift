import SwiftUI
import AppKit

/// Rich popover shown from the menu bar (window style).
struct MenuBarView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 12)

            recordButton
                .padding(.bottom, 10)

            if case let .recording(_, startedAt, appName) = state.recording {
                liveCard(startedAt: startedAt, appName: appName)
                    .padding(.bottom, 10)
            } else if !state.statusLine.isEmpty {
                Text(state.statusLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 10)
            }

            if !state.meetings.isEmpty {
                Text("RECENT")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 5)
                ForEach(state.meetings.prefix(3)) { meeting in
                    Button {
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
                Toggle("Allow server speech recognition", isOn: $state.allowServerSpeech)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .help("Off (default): strict on-device transcription. On: if on-device recognition is unavailable, audio is sent to Apple's free speech service instead.")
                Spacer()
            }
            .padding(.bottom, 8)

            HStack {
                Button("Open CedarNotes") {
                    openMainWindow()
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
                StatusPill(text: "Ready", color: CedarTheme.accent)
            case .starting:
                StatusPill(text: "Starting", color: .orange, pulsing: true)
            case .recording:
                StatusPill(text: "Recording", color: .red, pulsing: true)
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
        .disabled(state.recording == .starting)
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

    private func openMainWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
