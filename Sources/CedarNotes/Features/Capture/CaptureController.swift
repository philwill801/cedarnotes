import Foundation
import SwiftUI
import AppKit

/// Owns the live indicator window, pause state and snapshotting for the
/// current recording. AppState calls begin/end; the indicator calls pause/resume/stop.
@MainActor
final class CaptureController: ObservableObject {
    static let shared = CaptureController()

    @Published private(set) var clock = CaptureClock()
    @Published private(set) var now = Date()
    @Published var snapshotsEnabled: Bool {
        didSet { UserDefaults.standard.set(snapshotsEnabled, forKey: "cedarnotes.capture.snapshots") }
    }
    @Published var indicatorEnabled: Bool {
        didSet { UserDefaults.standard.set(indicatorEnabled, forKey: "cedarnotes.capture.indicator") }
    }

    private var ticker: Timer?
    private var panel: NSPanel?
    private let snapshotter = CaptureSnapshotter()
    private(set) var meetingId: Int64?

    private init() {
        let d = UserDefaults.standard
        snapshotsEnabled = d.object(forKey: "cedarnotes.capture.snapshots") as? Bool ?? true
        indicatorEnabled = d.object(forKey: "cedarnotes.capture.indicator") as? Bool ?? true
    }

    var isPaused: Bool { clock.phase == .paused }
    var isActive: Bool { clock.phase != .idle }
    var elapsedText: String { CaptureClock.format(clock.elapsed(at: now)) }

    func begin(meetingId: Int64, startedAt: Date, allowSnapshots: Bool = true) {
        self.meetingId = meetingId
        CapturePauseGate.shared.isPaused = false
        clock.begin(at: Date())
        now = Date()
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
        if snapshotsEnabled && allowSnapshots { snapshotter.start(meetingId: meetingId, startedAt: startedAt) }
        if indicatorEnabled { showPanel() }
    }

    func end() {
        clock.end(at: Date())
        CapturePauseGate.shared.isPaused = false
        ticker?.invalidate()
        ticker = nil
        snapshotter.stop()
        panel?.orderOut(nil)
        panel = nil
        meetingId = nil
    }

    func togglePause() {
        guard isActive else { return }
        if isPaused {
            clock.resume(at: Date())
            CapturePauseGate.shared.isPaused = false
        } else {
            clock.pause(at: Date())
            CapturePauseGate.shared.isPaused = true
        }
        now = Date()
    }

    func stopRecording() { AppState.shared.stopRecording() }

    private func showPanel() {
        if panel != nil { return }
        let host = NSHostingController(rootView: CaptureIndicatorView(controller: self))
        let p = NSPanel(contentViewController: host)
        p.styleMask = [.nonactivatingPanel, .borderless]
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.setContentSize(NSSize(width: 220, height: 40))
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.maxX - 240, y: f.maxY - 60))
        }
        p.orderFrontRegardless()
        panel = p
    }
}

struct CaptureIndicatorView: View {
    @ObservedObject var controller: CaptureController
    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(controller.isPaused ? Color.orange : Color.red)
                .frame(width: 10, height: 10)
            Text(controller.elapsedText)
                .font(.system(.body, design: .monospaced))
            Spacer(minLength: 0)
            Button { controller.togglePause() } label: {
                Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
            }
            .buttonStyle(.plain)
            .help(controller.isPaused ? "Resume transcription" : "Pause transcription")
            Button { controller.stopRecording() } label: {
                Image(systemName: "stop.fill")
            }
            .buttonStyle(.plain)
            .help("Stop recording")
        }
        .padding(.horizontal, 12)
        .frame(width: 220, height: 40)
        .background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial))
    }
}
