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
            // The SwiftUI Window scene stays uncreated until opened, so host the
            // real ContentView directly for the visual check.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let hosting = NSHostingView(rootView: ContentView().environmentObject(AppState.shared))
                let window = NSWindow(
                    contentRect: NSRect(x: 180, y: 160, width: 980, height: 640),
                    styleMask: [.titled, .closable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                window.title = "CedarNotes"
                window.contentView = hosting
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                NSLog("CedarNotes --show-window: hosted ContentView, \(NSApp.windows.count) window(s)")
            }
        }
    }
}
