import AppKit
import SwiftUI
import AVFoundation
import Speech
import ScreenCaptureKit
import ApplicationServices
import CoreGraphics

/// Separate the current process’s macOS grant from device or service readiness.
/// Settings can show a grant that has not taken effect for this process.
struct PermissionItem: Identifiable, Equatable {
    enum Status: Equatable {
        case working, notAsked, denied, unrecognized, unavailable
        var needsGrant: Bool { self == .notAsked || self == .denied || self == .unrecognized }
        var canResetGrant: Bool { self == .unrecognized }
    }
    let id: String          // screen, mic, speech, access
    let name: String
    let why: String
    var status: Status
    var detail: String
    let settingsURL: String
    var ok: Bool { status == .working }
}

enum PermissionCheck {
    static let bundleId = "com.cedarnotes.app"

    static let pane: [String: String] = [
        "screen": "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
        "mic": "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
        "speech": "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition",
        "access": "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
    ]
    static let tccServices: [String: String] = [
        "screen": "ScreenCapture", "mic": "Microphone", "speech": "SpeechRecognition", "access": "Accessibility",
    ]

    /// The exact Terminal command that clears one or all entries (also what the
    /// in-app reset button runs).
    static func resetArguments(_ ids: [String]) -> [[String]] {
        ids.compactMap { tccServices[$0] }.map { ["reset", $0, bundleId] }
    }

    /// A failed ScreenCaptureKit probe with a valid preflight grant is a
    /// readiness failure, not proof of an invalid privacy grant.
    static func screenStatus(granted: Bool, shareableDisplay: Bool) -> PermissionItem.Status {
        if !granted { return .unrecognized }
        return shareableDisplay ? .working : .unavailable
    }

    static func run() async -> [PermissionItem] {
        var items: [PermissionItem] = []

        // Screen & system audio (hears the other people on the call).
        var screen = PermissionItem(id: "screen", name: "Screen & System Audio Recording",
                                    why: "Hears the other people on the call.", status: .working,
                                    detail: "Working", settingsURL: pane["screen"]!)
        let screenGrant = CGPreflightScreenCaptureAccess()
        var displayAvailable = false
        if screenGrant {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                displayAvailable = !content.displays.isEmpty
            } catch {
                NSLog("CedarNotes: screen readiness probe failed: \(error.localizedDescription)")
            }
        }
        screen.status = screenStatus(granted: screenGrant, shareableDisplay: displayAvailable)
        if screen.status == .unrecognized {
            screen.detail = "macOS hasn’t made this grant available to CedarNotes. If it’s already on in Settings, quit and reopen CedarNotes after any active recording."
        } else if screen.status == .unavailable {
            screen.detail = "Allowed, but ScreenCaptureKit couldn’t find a shareable display. Check again in an unlocked desktop session."
        }
        items.append(screen)

        // Microphone (your voice).
        var mic = PermissionItem(id: "mic", name: "Microphone", why: "Records your side of the call.",
                                 status: .working, detail: "Working", settingsURL: pane["mic"]!)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            let engine = AVAudioEngine()
            let f = engine.inputNode.outputFormat(forBus: 0)
            if f.sampleRate <= 0 || f.channelCount == 0 {
                mic.status = .unavailable
                mic.detail = "Allowed, but no microphone input is available. Check your input device in System Settings > Sound."
            }
        case .notDetermined: mic.status = .notAsked; mic.detail = "Not allowed yet."
        default: mic.status = .denied; mic.detail = "Turned off in System Settings."
        }
        items.append(mic)

        // Speech recognition (turns audio into text, on this Mac).
        var speech = PermissionItem(id: "speech", name: "Speech Recognition", why: "Transcribes on this Mac.",
                                    status: .working, detail: "Working", settingsURL: pane["speech"]!)
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            if #unavailable(macOS 26.0) {
                let r = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
                if r == nil || r?.isAvailable == false {
                    speech.status = .unavailable
                    speech.detail = "Allowed, but the speech engine is not ready. Try checking again in a minute."
                }
            }
        case .notDetermined: speech.status = .notAsked; speech.detail = "Not allowed yet."
        default: speech.status = .denied; speech.detail = "Turned off in System Settings."
        }
        items.append(speech)

        // Accessibility (reads who is speaking in Zoom / Meet / Teams).
        var access = PermissionItem(id: "access", name: "Accessibility", why: "Reads speaker names from the call window.",
                                    status: .working, detail: "Working", settingsURL: pane["access"]!)
        if !AXIsProcessTrusted() {
            access.status = .unrecognized
            access.detail = "macOS hasn’t made this grant available. Optional: it helps label speakers in supported call apps."
        } else {
            // Check service readiness independently of the grant.
            var focused: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(),
                                                    kAXFocusedApplicationAttribute as CFString, &focused)
            if err == .apiDisabled || err == .notImplemented {
                access.status = .unavailable
                access.detail = "Allowed, but the accessibility service is unavailable. This does not prevent recording."
            }
        }
        items.append(access)
        return items
    }

    /// Ask macOS for whatever has not been asked yet (shows the system prompts).
    @MainActor static func requestMissing(_ items: [PermissionItem]) async {
        for it in items where it.status == .notAsked || it.status == .unrecognized {
            switch it.id {
            case "screen": _ = CGRequestScreenCaptureAccess()
            case "mic": _ = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in AVCaptureDevice.requestAccess(for: .audio) { c.resume(returning: $0) } }
            case "speech": _ = await ChannelTranscriber.requestAuthorization()
            case "access": _ = SpeakerTagger.requestAccess()
            default: break
            }
        }
    }

    /// Only called after explicit confirmation for the one selected grant.
    static func reset(_ id: String) -> Bool {
        guard let args = resetArguments([id]).first else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = args
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

}

@MainActor
final class PermissionModel: ObservableObject {
    static let shared = PermissionModel()
    @Published var items: [PermissionItem] = []
    @Published var checking = false
    @Published var checkedOnce = false
    @Published var resetMessage: String?
    var needsGrant: [PermissionItem] { items.filter { $0.status.needsGrant } }
    var unavailable: [PermissionItem] { items.filter { $0.status == .unavailable } }
    var allGood: Bool { checkedOnce && items.allSatisfy(\.ok) }

    private var watcher: Timer?

    /// While anything is still marked as a problem, look again every few
    /// seconds, so granting a switch in System Settings clears the warning
    /// without a relaunch or a click (the popover never gets "became active").
    private func startWatching() {
        guard watcher == nil else { return }
        watcher = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.checking, self.checkedOnce, !self.allGood else { return }
                self.refresh()
            }
        }
    }

    func refresh() {
        startWatching()
        guard !checking else { return }
        checking = true
        Task {
            let r = await PermissionCheck.run()
            items = r
            checking = false
            checkedOnce = true
        }
    }

    func request(_ id: String) {
        guard !checking, AppState.shared.recording == .idle else { return }
        checking = true
        Task {
            let current = await PermissionCheck.run()
            if AppState.shared.recording == .idle {
                await PermissionCheck.requestMissing(current.filter { $0.id == id })
            }
            items = await PermissionCheck.run()
            checking = false
            checkedOnce = true
        }
    }

    func reset(_ id: String) {
        guard !checking, AppState.shared.recording == .idle else { return }
        checking = true
        resetMessage = nil
        Task {
            let current = await PermissionCheck.run()
            if AppState.shared.recording == .idle,
               let item = current.first(where: { $0.id == id }), item.status.canResetGrant {
                resetMessage = PermissionCheck.reset(id)
                    ? "Cleared \(item.name) only. Quit and reopen CedarNotes, then grant access in System Settings."
                    : "macOS couldn’t clear \(item.name). No other permission was changed."
            }
            items = await PermissionCheck.run()
            checking = false
            checkedOnce = true
        }
    }

}

struct PermissionsView: View {
    @ObservedObject var model = PermissionModel.shared
    @ObservedObject private var state = AppState.shared
    @State private var resetItem: PermissionItem?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ready to record?").font(.title3.bold())
            Text("Permission and device readiness are checked separately. Accessibility is optional for recording.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(model.items) { it in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: it.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(it.ok ? Color.green : Color.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(it.name).font(.subheadline.weight(.semibold))
                        Text(it.ok ? it.why : it.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if it.status.needsGrant {
                        VStack(alignment: .trailing, spacing: 5) {
                            Button("Open Settings") {
                                if let u = URL(string: it.settingsURL) { NSWorkspace.shared.open(u) }
                            }
                            if it.status != .denied {
                                Button("Request Access") { model.request(it.id) }
                                    .disabled(model.checking || state.recording != .idle)
                            }
                            if it.status.canResetGrant {
                                Button("Reset…") { resetItem = it }
                                    .disabled(model.checking || state.recording != .idle)
                            }
                        }.controlSize(.small)
                    }
                }
            }
            if model.items.isEmpty { ProgressView().controlSize(.small) }
            Divider()
            HStack {
                Button("Check again") { model.refresh() }.disabled(model.checking)
                Spacer()
            }
            if let message = model.resetMessage {
                Text(message).font(.caption2).foregroundStyle(.secondary)
            }
            if model.allGood {
                Text("All four checks passed.").font(.caption).foregroundStyle(.green)
            }
        }
        .padding(18)
        .frame(width: 440)
        .onAppear { model.refresh() }
        .alert(item: $resetItem) { item in
            Alert(title: Text("Reset \(item.name)?"),
                  message: Text("Try quitting and reopening first if the switch is already on. A reset clears only this grant. macOS will need your approval again."),
                  primaryButton: .destructive(Text("Reset This Permission")) { model.reset(item.id) },
                  secondaryButton: .cancel())
        }
    }
}

/// Small strip: green when fine, an orange call to action when not.
struct PermissionStrip: View {
    @ObservedObject var model = PermissionModel.shared
    @State private var showing = false
    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 6) {
                let attention = !model.needsGrant.isEmpty || !model.unavailable.isEmpty
                Image(systemName: attention ? "exclamationmark.shield.fill" : "checkmark.shield")
                    .foregroundStyle(attention ? Color.orange : Color.secondary)
                Text(!model.needsGrant.isEmpty ? "Review permissions"
                     : !model.unavailable.isEmpty ? "Check recording readiness"
                     : model.checkedOnce ? "Permissions OK" : "Check permissions")
                    .font(.caption)
                    .foregroundStyle(attention ? Color.orange : Color.secondary)
                Spacer()
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showing) {
            VStack(spacing: 0) {
                PermissionsView()
                HStack { Spacer(); Button("Done") { showing = false }.padding([.trailing, .bottom], 14) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }
}
