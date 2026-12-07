import AppKit
import SwiftUI

/// Small floating prompt shown when a Zoom / Meet / Teams call is detected:
/// "Start capturing?" Nothing records until the user clicks Start.
@MainActor
final class StartPrompt {
    static let shared = StartPrompt()
    private var panel: NSPanel?
    private var autoDismiss: Task<Void, Never>?
    var isShowing: Bool { panel != nil }

    func show(appName: String, onStart: @escaping () -> Void, onDecline: @escaping () -> Void) {
        guard panel == nil else { return }
        let view = StartPromptView(
            appName: appName,
            start: { [weak self] in self?.close(); onStart() },
            decline: { [weak self] in self?.close(); onDecline() }
        )
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 340, height: 140)
        let p = NSPanel(contentRect: host.frame,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.contentView = host
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.maxX - host.frame.width - 16, y: f.maxY - host.frame.height - 16))
        }
        p.orderFrontRegardless()
        panel = p
        LaunchLog.log("start prompt shown for \(appName)")
        // No answer for 90 seconds counts as "not now" for this call.
        autoDismiss?.cancel()
        autoDismiss = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            guard !Task.isCancelled, let self, self.panel != nil else { return }
            self.close()
            onDecline()
        }
    }

    func close() {
        autoDismiss?.cancel()
        autoDismiss = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

struct StartPromptView: View {
    let appName: String
    let start: () -> Void
    let decline: () -> Void
    @ObservedObject var perms = PermissionModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                AppIconMark(size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(appName.isEmpty || appName == "Manual" ? "Call detected" : "\(appName) call detected")
                        .font(.headline)
                    Text("Capture and transcribe it on this Mac?")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            if !perms.problems.isEmpty {
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    perms.fixAll()
                } label: {
                    Label("\(perms.problems.count) permission\(perms.problems.count == 1 ? "" : "s") not working. Fix now", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }.buttonStyle(.plain)
            }
            HStack(spacing: 8) {
                Button(action: start) {
                    Label("Start capturing", systemImage: "record.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(CedarTheme.accent)
                Button("Not now", action: decline)
                    .buttonStyle(.bordered)
            }
            .controlSize(.regular)
        }
        .padding(14)
        .frame(width: 340, height: 140)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }
}

/// What to do when a call has been seen for ~10 seconds while idle.
enum PromptDecision: Equatable {
    case showPrompt, autoStart, wait
}

func decideOnDetectedCall(askFirst: Bool, declinedThisCall: Bool, promptShowing: Bool) -> PromptDecision {
    guard askFirst else { return .autoStart }
    if declinedThisCall || promptShowing { return .wait }
    return .showPrompt
}
