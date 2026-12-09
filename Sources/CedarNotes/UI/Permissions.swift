import AppKit
import SwiftUI
import AVFoundation
import Speech
import ScreenCaptureKit
import ApplicationServices
import CoreGraphics

/// Checks that the four permissions CedarNotes needs actually WORK, not just that
/// a switch shows as on. After an unsigned update macOS can show a stale "on"
/// entry that no longer applies, so each check also exercises the real API.
struct PermissionItem: Identifiable, Equatable {
    enum Status: Equatable { case working, notAsked, denied, stale }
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

    static func run() async -> [PermissionItem] {
        var items: [PermissionItem] = []

        // Screen & system audio (hears the other people on the call).
        var screen = PermissionItem(id: "screen", name: "Screen & System Audio Recording",
                                    why: "Hears the other people on the call.", status: .working,
                                    detail: "Working", settingsURL: pane["screen"]!)
        if !CGPreflightScreenCaptureAccess() {
            screen.status = .notAsked
            screen.detail = "Not allowed yet."
        } else {
            do { _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) }
            catch {
                screen.status = .stale
                screen.detail = "Shows as on, but macOS refuses audio capture. Reset and re-allow."
            }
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
                mic.status = .stale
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
            let r = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
            if r == nil || r?.isAvailable == false {
                speech.status = .stale
                speech.detail = "Allowed, but the speech engine is not ready. It may still be downloading; try again in a minute."
            }
        case .notDetermined: speech.status = .notAsked; speech.detail = "Not allowed yet."
        default: speech.status = .denied; speech.detail = "Turned off in System Settings."
        }
        items.append(speech)

        // Accessibility (reads who is speaking in Zoom / Meet / Teams).
        var access = PermissionItem(id: "access", name: "Accessibility", why: "Reads speaker names from the call window.",
                                    status: .working, detail: "Working", settingsURL: pane["access"]!)
        if !AXIsProcessTrusted() {
            access.status = .notAsked
            access.detail = "Not allowed yet."
        } else {
            // A real call: stale grants return apiDisabled / cannotComplete.
            var focused: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(),
                                                    kAXFocusedApplicationAttribute as CFString, &focused)
            if err == .apiDisabled || err == .notImplemented {
                access.status = .stale
                access.detail = "Shows as on, but macOS is not honoring it. Reset and re-allow."
            }
        }
        items.append(access)
        return items
    }

    /// Ask macOS for whatever has not been asked yet (shows the system prompts).
    @MainActor static func requestMissing(_ items: [PermissionItem]) async {
        for it in items where it.status == .notAsked {
            switch it.id {
            case "screen": _ = CGRequestScreenCaptureAccess(); _ = await SystemAudioCapture.requestPermission()
            case "mic": _ = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in AVCaptureDevice.requestAccess(for: .audio) { c.resume(returning: $0) } }
            case "speech": _ = await ChannelTranscriber.requestAuthorization()
            case "access": _ = SpeakerTagger.requestAccess()
            default: break
            }
        }
    }

    /// Clear the stuck entries with tccutil, then ask again.
    static func reset(_ ids: [String]) {
        for args in resetArguments(ids) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            p.arguments = args
            try? p.run()
            p.waitUntilExit()
        }
    }
}

@MainActor
final class PermissionModel: ObservableObject {
    static let shared = PermissionModel()
    @Published var items: [PermissionItem] = []
    @Published var checking = false
    @Published var checkedOnce = false
    var problems: [PermissionItem] { items.filter { !$0.ok } }
    var allGood: Bool { checkedOnce && problems.isEmpty }

    private var watcher: Timer?

    /// While anything is still marked as a problem, look again every few
    /// seconds, so granting a switch in System Settings clears the warning
    /// without a relaunch or a click (the popover never gets "became active").
    private func startWatching() {
        guard watcher == nil else { return }
        watcher = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.checking, self.checkedOnce, !self.problems.isEmpty else { return }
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

    /// One click: ask for what is missing; reset stuck/denied entries; re-ask.
    func fixAll() {
        guard !checking else { return }
        checking = true
        Task {
            let current = await PermissionCheck.run()
            let stuck = current.filter { $0.status == .stale || $0.status == .denied }.map { $0.id }
            if !stuck.isEmpty { PermissionCheck.reset(stuck) }
            let after = await PermissionCheck.run()
            await PermissionCheck.requestMissing(after)
            items = await PermissionCheck.run()
            checking = false
            checkedOnce = true
        }
    }
}

struct PermissionsView: View {
    @ObservedObject var model = PermissionModel.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ready to record?").font(.title3.bold())
            Text("Each check below uses the real thing, not just the switch in System Settings.")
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
                    if !it.ok {
                        Button("Open Settings") {
                            if let u = URL(string: it.settingsURL) { NSWorkspace.shared.open(u) }
                        }.controlSize(.small)
                    }
                }
            }
            if model.items.isEmpty { ProgressView().controlSize(.small) }
            Divider()
            HStack {
                Button("Check again") { model.refresh() }.disabled(model.checking)
                Spacer()
                if !model.problems.isEmpty {
                    Button("Fix everything") { model.fixAll() }
                        .buttonStyle(.borderedProminent).tint(CedarTheme.accent).disabled(model.checking)
                }
            }
            if !model.problems.isEmpty {
                Text("Fix everything clears the stuck entries and asks macOS again. Click Allow on each prompt. If Screen Recording asks you to reopen CedarNotes, choose Later, then press Check again.")
                    .font(.caption2).foregroundStyle(.secondary)
            } else if model.allGood {
                Text("All four work. You are set to record.").font(.caption).foregroundStyle(.green)
            }
        }
        .padding(18)
        .frame(width: 440)
        .onAppear { model.refresh() }
    }
}

/// Small strip: green when fine, an orange call to action when not.
struct PermissionStrip: View {
    @ObservedObject var model = PermissionModel.shared
    @State private var showing = false
    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 6) {
                Image(systemName: model.problems.isEmpty ? "checkmark.shield" : "exclamationmark.shield.fill")
                    .foregroundStyle(model.problems.isEmpty ? Color.secondary : Color.orange)
                Text(model.problems.isEmpty
                     ? (model.checkedOnce ? "Permissions OK" : "Check permissions")
                     : "\(model.problems.count) permission\(model.problems.count == 1 ? "" : "s") need fixing")
                    .font(.caption)
                    .foregroundStyle(model.problems.isEmpty ? Color.secondary : Color.orange)
                Spacer()
                if !model.problems.isEmpty {
                    Text("Fix").font(.caption.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange))
                        .onTapGesture { model.fixAll() }
                }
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
