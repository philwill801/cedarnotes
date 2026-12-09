import SwiftUI

struct VoiceTypingSidebarLink: View {
    var body: some View {
        Button { FeatureNav.shared.route = .voiceTyping } label: {
            Label("Voice typing", systemImage: "mic")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12).padding(.vertical, 4)
    }
}

struct VoiceTypingRouteView: View {
    @ObservedObject private var settings = VoiceTypingSettings.shared
    @ObservedObject private var engine = VoiceTypingEngine.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Voice typing").font(.title2.bold())
                Text("Dictate into any app. Speech is recognized on this Mac and nothing is sent anywhere.")
                    .foregroundStyle(.secondary)
                Toggle("Turn on voice typing", isOn: $settings.enabled)

                HStack {
                    Text("Shortcut")
                    TextField("ctrl+option+space", text: $settings.hotkeySpec)
                        .textFieldStyle(.roundedBorder).frame(width: 220)
                    if let hk = settings.hotkey {
                        Text(hk.description).foregroundStyle(.secondary)
                    } else {
                        Text("Needs a modifier (ctrl, option, shift, cmd) and one key").foregroundStyle(.red)
                    }
                }
                Picker("How it works", selection: $settings.modeRaw) {
                    ForEach(HotkeyConfig.Mode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .frame(maxWidth: 420)
                Picker("Style", selection: $settings.styleRaw) {
                    ForEach(DictationStyle.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented).frame(maxWidth: 360)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Personal dictionary").font(.headline)
                    Text("One per line: heard => written. Example: cedar notes => CedarNotes")
                        .font(.callout).foregroundStyle(.secondary)
                    TextEditor(text: $settings.dictionaryText)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 120)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.3)))
                }

                VoiceTypingExtrasSection()
                HStack {
                    Image(systemName: VoiceTypingInserter.accessibilityTrusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(VoiceTypingInserter.accessibilityTrusted ? .green : .orange)
                    Text(VoiceTypingInserter.accessibilityTrusted
                         ? "Accessibility is allowed, so text can be pasted into other apps."
                         : "Accessibility is needed to paste into other apps. Without it, text is copied to the clipboard.")
                        .font(.callout)
                    if !VoiceTypingInserter.accessibilityTrusted {
                        Button("Allow") { VoiceTypingInserter.requestAccessibility() }
                    }
                }
                if !engine.status.isEmpty { Text(engine.status).font(.callout).foregroundStyle(.secondary) }
                Button(engine.listening ? "Stop and insert" : "Try it now") {
                    engine.listening ? engine.finish() : engine.begin()
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct VoiceTypingDetailSection: View {
    let meeting: Meeting
    var body: some View { EmptyView() }
}

enum VoiceTypingFeature {
    @MainActor static func start() { applySettings() }
    @MainActor static func meetingFinished(id: Int64) {}

    /// Register or remove the global hotkey to match the settings.
    @MainActor static func applySettings() {
        let s = VoiceTypingSettings.shared
        if s.enabled, let hk = s.hotkey {
            GlobalHotkey.shared.onPress = { VoiceTypingEngine.shared.hotkeyPressed() }
            GlobalHotkey.shared.onRelease = { VoiceTypingEngine.shared.hotkeyReleased() }
            GlobalHotkey.shared.register(hk)
        } else {
            GlobalHotkey.shared.unregister()
        }
    }
}
