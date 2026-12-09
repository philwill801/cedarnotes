import Foundation
import AVFoundation
import AppKit
import SwiftUI

/// Records the microphone with the same on-device engines the app uses for calls,
/// cleans the text, and pastes it into the focused app. Not CI-testable.
@MainActor
final class VoiceTypingEngine: ObservableObject {
    static let shared = VoiceTypingEngine()

    @Published private(set) var listening = false
    @Published private(set) var partial = ""
    @Published private(set) var status = ""

    private var mic: MicCapture?
    private var transcriber: (any LiveChannelTranscribing)?
    private var finals: [String] = []
    private var panel: NSPanel?
    private let converter = PCMConverter()

    func hotkeyPressed() {
        let s = VoiceTypingSettings.shared
        switch s.mode {
        case .toggle: listening ? finish() : begin()
        case .hold: if !listening { begin() }
        }
    }

    func hotkeyReleased() {
        if VoiceTypingSettings.shared.mode == .hold, listening { finish() }
    }

    func begin() {
        guard !listening else { return }
        // Do not fight a running call recording for the microphone.
        if case .idle = AppState.shared.recording {} else {
            status = "Voice typing is off while a call is being recorded."
            return
        }
        if !VoiceTypingInserter.accessibilityTrusted { VoiceTypingInserter.requestAccessibility() }
        Task {
            guard await MicCapture.requestPermission() else {
                status = "Microphone access is off for CedarNotes."
                return
            }
            startListening()
        }
    }

    private func startListening() {
        finals = []
        partial = ""
        status = ""
        let t: any LiveChannelTranscribing
        if #available(macOS 26.0, *) {
            t = AnalyzerChannelTranscriber(channel: .you)
        } else {
            t = ChannelTranscriber(channel: .you)
        }
        t.onFinal = { [weak self] text, _ in Task { @MainActor in self?.finals.append(text) } }
        t.onPartial = { [weak self] text in Task { @MainActor in self?.partial = text } }
        t.onFatalError = { [weak self] msg in Task { @MainActor in self?.status = msg } }
        t.onStatus = { [weak self] msg in Task { @MainActor in self?.status = msg } }
        t.onError = { _ in }
        let m = MicCapture(converter: converter)
        m.onBuffer = { buffer in t.append(buffer) }
        do {
            t.start(meetingStart: Date())
            try m.start()
        } catch {
            status = "Could not start the microphone: \(error.localizedDescription)"
            t.stop()
            return
        }
        transcriber = t
        mic = m
        listening = true
        showPanel()
    }

    func finish() {
        guard listening else { return }
        listening = false
        let m = mic, t = transcriber
        mic = nil
        transcriber = nil
        m?.stop()
        t?.endAudio()
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            t?.stop()
            var parts = finals
            let tail = partial.trimmingCharacters(in: .whitespacesAndNewlines)
            if parts.isEmpty, !tail.isEmpty { parts.append(tail) }
            partial = ""
            hidePanel()
            let raw = parts.joined(separator: " ")
            let s = VoiceTypingSettings.shared
            let appName = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
            let style = AppStyleRules.style(forApp: appName, rules: AppStyleRules.rules, fallback: s.style)
            let text = VoiceTypingCleanup.clean(raw, style: style, dictionary: s.dictionary)
            guard !text.isEmpty else { return }
            DictationHistory.record(text: text, app: appName)
            if VoiceTypingInserter.accessibilityTrusted {
                VoiceTypingInserter.insertIntoFocusedApp(text)
            } else {
                // Cannot paste without Accessibility; leave the text on the clipboard.
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                status = "Copied to the clipboard. Allow CedarNotes in Privacy & Security > Accessibility to paste automatically."
            }
        }
    }

    private func showPanel() {
        if panel != nil { return }
        let host = NSHostingController(rootView: VoiceTypingIndicator(engine: self))
        let p = NSPanel(contentViewController: host)
        p.styleMask = [.nonactivatingPanel, .borderless]
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.backgroundColor = .clear
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.setContentSize(NSSize(width: 260, height: 36))
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.midX - 130, y: f.minY + 60))
        }
        p.orderFrontRegardless()
        panel = p
    }

    private func hidePanel() {
        panel?.orderOut(nil)
        panel = nil
    }
}

struct VoiceTypingIndicator: View {
    @ObservedObject var engine: VoiceTypingEngine
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.fill").foregroundColor(.red)
            Text(engine.partial.isEmpty ? "Listening..." : String(engine.partial.suffix(40)))
                .font(.callout).lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(width: 260, height: 36)
        .background(Capsule().fill(.regularMaterial))
    }
}
