import Foundation
import CoreGraphics

enum CaptureTests {
    private static func makeImage(_ draw: (CGContext) -> Void) -> CGImage? {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(ctx)
        return ctx.makeImage()
    }

    @MainActor static func run() -> [(String, Bool)] {
        var out: [(String, Bool)] = []

        // Duplicate frames
        let left = makeImage { c in
            c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            c.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 32, height: 64))
        }
        let leftAgain = makeImage { c in
            c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            c.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 32, height: 64))
        }
        let right = makeImage { c in
            c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            c.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 32, y: 0, width: 32, height: 64))
        }
        if let l = left, let l2 = leftAgain, let r = right,
           let hl = SnapshotHash.averageHash(l), let hl2 = SnapshotHash.averageHash(l2), let hr = SnapshotHash.averageHash(r) {
            out.append(("identical frames are duplicates", SnapshotHash.isDuplicate(hl2, recent: [hl])))
            out.append(("different frames are not duplicates", !SnapshotHash.isDuplicate(hr, recent: [hl])))
        } else {
            out.append(("synthetic images build", false))
        }

        // Pause state machine
        var c = CaptureClock()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        c.begin(at: t0)
        out.append(("clock runs", c.phase == .running && c.elapsed(at: t0.addingTimeInterval(10)) == 10))
        c.pause(at: t0.addingTimeInterval(10))
        out.append(("clock pauses and freezes", c.phase == .paused && c.elapsed(at: t0.addingTimeInterval(100)) == 10))
        c.resume(at: t0.addingTimeInterval(100))
        out.append(("clock resumes without paused time", c.elapsed(at: t0.addingTimeInterval(105)) == 15))
        c.resume(at: t0.addingTimeInterval(200)) // no-op while running
        out.append(("resume while running is a no-op", c.elapsed(at: t0.addingTimeInterval(105)) == 15))
        c.end(at: t0.addingTimeInterval(110))
        out.append(("clock ends idle with total", c.phase == .idle && c.elapsed(at: t0.addingTimeInterval(500)) == 20))
        out.append(("clock format", CaptureClock.format(75) == "01:15" && CaptureClock.format(3725) == "1:02:05"))
        var idle = CaptureClock()
        idle.pause(at: t0)
        out.append(("pause while idle is a no-op", idle.phase == .idle))

        let gate = CapturePauseGate()
        gate.isPaused = true
        out.append(("pause gate flag", gate.isPaused))
        gate.isPaused = false
        out.append(("pause gate clears", !gate.isPaused))

        // Snapshot encrypt/decrypt
        let key = [UInt8](repeating: 7, count: 32)
        let payload = Data("pretend png bytes".utf8)
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("capture-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(CaptureSnapshotStore.fileName(t: 12.5))
        let wrote = CaptureSnapshotStore.writeEncrypted(payload, to: file, key: key)
        let raw = (try? Data(contentsOf: file)) ?? Data()
        out.append(("snapshot file is not plaintext", wrote && !raw.isEmpty && raw != payload && raw.range(of: payload) == nil))
        out.append(("snapshot decrypts to original", CaptureSnapshotStore.readDecrypted(from: file, key: key) == payload))
        out.append(("wrong key fails to decrypt", CaptureSnapshotStore.readDecrypted(from: file, key: [UInt8](repeating: 8, count: 32)) == nil))
        let listed = CaptureSnapshotStore.list(in: dir)
        out.append(("snapshot list reads offset", listed.count == 1 && listed[0].t == 12.5))
        out.append(("snapshot filename parse", CaptureSnapshotStore.offset(fromFileName: "snap-3000.png.enc") == 3 && CaptureSnapshotStore.offset(fromFileName: "x.png") == nil))
        try? FileManager.default.removeItem(at: dir)

        // Consent
        out.append(("consent has templates with text", CaptureConsent.templates.count >= 3 && CaptureConsent.templates.allSatisfy { !$0.text.isEmpty }))
        out.append(("consent ids unique", Set(CaptureConsent.templates.map { $0.id }).count == CaptureConsent.templates.count))
        out.append(("consent unknown id falls back", CaptureConsent.template(id: "nope").id == CaptureConsent.templates[0].id))
        out.append(("consent render adds name", CaptureConsent.render(CaptureConsent.templates[0], yourName: "Phil").hasSuffix("- Phil")))

        // Window choice
        out.append(("zoom window chosen", CaptureSnapshotter.isCallWindow(bundleID: "us.zoom.xos", title: "")))
        out.append(("chrome meet tab chosen", CaptureSnapshotter.isCallWindow(bundleID: "com.google.Chrome", title: "Meet - abc-defg-hij")))
        out.append(("random chrome tab skipped", !CaptureSnapshotter.isCallWindow(bundleID: "com.google.Chrome", title: "Inbox")))
        out.append(("other app skipped", !CaptureSnapshotter.isCallWindow(bundleID: "com.apple.Notes", title: "Zoom notes")))
        return out
    }
}
