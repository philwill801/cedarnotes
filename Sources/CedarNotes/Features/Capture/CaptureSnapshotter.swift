import Foundation
import AppKit
import ScreenCaptureKit
import CoreGraphics

/// Low-rate screenshots of the call window while recording. Frames that look
/// like the previous ones are skipped, so a long static slide is stored once.
/// Stored encrypted. Not CI-testable (needs Screen Recording permission and a
/// real call window).
@MainActor
final class CaptureSnapshotter {
    private var task: Task<Void, Never>?
    private var recentHashes: [UInt64] = []
    private(set) var savedCount = 0

    static let callBundleHints = ["us.zoom.xos", "com.microsoft.teams", "com.microsoft.teams2",
                                  "com.google.Chrome", "com.apple.Safari", "company.thebrowser.Browser",
                                  "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.Browser"]
    static let titleHints = ["zoom", "meet", "teams", "webex", "sharing", "presenting"]

    /// Pure choice of which window to capture; testable.
    static func isCallWindow(bundleID: String, title: String) -> Bool {
        let t = title.lowercased()
        if bundleID == "us.zoom.xos" || bundleID.hasPrefix("com.microsoft.teams") { return true }
        guard callBundleHints.contains(bundleID) else { return false }
        return titleHints.contains { t.contains($0) }
    }

    func start(meetingId: Int64, startedAt: Date, interval: TimeInterval = 15) {
        stop()
        recentHashes = []
        savedCount = 0
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                if Task.isCancelled { break }
                guard let self else { return }
                if CapturePauseGate.shared.isPaused { continue }
                await self.grab(meetingId: meetingId, startedAt: startedAt)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func grab(meetingId: Int64, startedAt: Date) async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return }
        let candidates = content.windows.filter { w in
            guard let app = w.owningApplication, w.frame.width > 300, w.frame.height > 200 else { return false }
            return CaptureSnapshotter.isCallWindow(bundleID: app.bundleIdentifier, title: w.title ?? "")
        }
        guard let win = candidates.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return }
        let filter = SCContentFilter(desktopIndependentWindow: win)
        let cfg = SCStreamConfiguration()
        cfg.width = Int(min(win.frame.width, 1600))
        cfg.height = Int(min(win.frame.width, 1600) * win.frame.height / max(win.frame.width, 1))
        cfg.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else { return }
        guard let hash = SnapshotHash.averageHash(image) else { return }
        if SnapshotHash.isDuplicate(hash, recent: recentHashes) { return }
        recentHashes.append(hash)
        if recentHashes.count > 6 { recentHashes.removeFirst() }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        if CaptureSnapshotStore.save(png: png, meetingId: meetingId, t: Date().timeIntervalSince(startedAt)) {
            savedCount += 1
        }
    }
}
