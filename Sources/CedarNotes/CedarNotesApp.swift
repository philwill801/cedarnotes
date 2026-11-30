import SwiftUI
import AppKit

@main
struct CedarNotesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState.shared

    init() {
        // Headless CI verification: `CedarNotes --selftest <fixtures> <workDir>`
        // runs checks and exits before any UI or app state comes up.
        if SelfTest.invoked { SelfTest.run() }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environmentObject(state)
        } label: {
            Image(systemName: menuBarSymbol)
                .symbolRenderingMode(.palette)
        }
        .menuBarExtraStyle(.window)

        Window("CedarNotes", id: "main") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 780, minHeight: 500)
        }
        .defaultSize(width: 980, height: 640)
    }

    private var menuBarSymbol: String {
        switch state.recording {
        case .idle: return "waveform"
        case .starting: return "ellipsis.circle"
        case .recording: return "dot.radiowaves.left.and.right"
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar app: no Dock icon until a window is open.
        NSApp.setActivationPolicy(.accessory)
        // CI verification hook: force the main window visible so a headless
        // screenshot can prove the UI renders.
        if CommandLine.arguments.contains("--show-window") {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                NSLog("CedarNotes --show-window: \(NSApp.windows.count) window(s)")
                for window in NSApp.windows where !(window is NSPanel) || window.canBecomeKey {
                    window.makeKeyAndOrderFront(nil)
                }
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}
