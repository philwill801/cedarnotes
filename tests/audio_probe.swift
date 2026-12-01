import AVFoundation
import ScreenCaptureKit
import Foundation

// What can this Mac actually capture? Run: swift tests/audio_probe.swift
print("== audio input devices ==")
let discovery = AVCaptureDevice.DiscoverySession(
    deviceTypes: [.microphone, .external],
    mediaType: .audio,
    position: .unspecified
)
print(discovery.devices.isEmpty ? "(none)" : discovery.devices.map { $0.localizedName }.joined(separator: ", "))
print("mic authorization raw: \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")

print("== screen/system-audio capture attempt ==")
let sem = DispatchSemaphore(value: 0)
Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            print("shareable content: no displays")
            sem.signal()
            return
        }
        print("shareable content ok: \(content.displays.count) display(s), \(content.windows.count) window(s)")
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try await stream.startCapture()
        print("SCStream audio capture STARTED (permission granted on this machine)")
    } catch {
        print("capture error: \(error.localizedDescription)")
    }
    sem.signal()
}
if sem.wait(timeout: .now() + 20) == .timedOut {
    print("SCStream attempt timed out after 20s")
}

