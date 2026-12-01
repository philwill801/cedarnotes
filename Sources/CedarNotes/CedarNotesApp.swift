import SwiftUI
import AppKit

@main
struct CedarNotesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState.shared

    init() {
        // Headless CI verification: these flags run checks and exit before any
        // UI or app state comes up.
        if SelfTest.invoked { SelfTest.run() }
        if SelfTest.splitTestInvoked { SelfTest.runSplitTest() }
        if SelfTest.transcribeTestInvoked { SelfTest.runTranscribeTest() }
        if SelfTest.summarizeTestInvoked { SelfTest.runSummarizeTest() }
        if SelfTest.captureTestInvoked { SelfTest.runCaptureTest() }
        if SelfTest.calendarTestInvoked { SelfTest.runCalendarTest() }
        if SelfTest.dbkeyTestInvoked { SelfTest.runDBKeyTest() }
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

        mainWindowScene
    }

    /// The main window. On macOS 15+ it opens at launch; on macOS 14 the
    /// AppDelegate hosts ContentView itself instead.
    @SceneBuilder
    private var mainWindowScene: some Scene {
        if #available(macOS 15, *) {
            Window("CedarNotes", id: "main") {
                ContentView()
                    .environmentObject(state)
                    .frame(minWidth: 780, minHeight: 500)
            }
            .defaultSize(width: 980, height: 640)
            .defaultLaunchBehavior(.presented)
        } else {
            Window("CedarNotes", id: "main") {
                ContentView()
                    .environmentObject(state)
                    .frame(minWidth: 780, minHeight: 500)
            }
            .defaultSize(width: 980, height: 640)
        }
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
    private var hostedWindow: NSWindow?

    /// Hosts ContentView in a plain NSWindow: used on macOS 14 (where the
    /// Window scene does not open at launch) and by the CI --show-window hook.
    func showHostedWindow() {
        if let w = hostedWindow, w.isVisible {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 180, y: 160, width: 980, height: 640),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "CedarNotes"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView().environmentObject(AppState.shared))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        hostedWindow = window
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, #unavailable(macOS 15) {
            showHostedWindow()
        }
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Dock icon always visible while running so it's obvious the app is up;
        // the menu bar icon remains for quick access.
        NSApp.setActivationPolicy(.regular)
        // macOS 14 fallback: the Window scene's defaultLaunchBehavior is 15+,
        // so host ContentView ourselves on older systems.
        if #unavailable(macOS 15) {
            showHostedWindow()
        }
        // Dock click with no visible window reopens the main window. (macOS 15+
        // restores the scene window itself; this covers the hosted fallback.)
        // CI verification hook: force the main window visible so a headless
        // screenshot can prove the UI renders.
        if CommandLine.arguments.contains("--show-window") {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self.showHostedWindow()
                NSLog("CedarNotes --show-window: hosted ContentView, \(NSApp.windows.count) window(s)")
            }
        }
        // CI visual pass over a seeded library: list -> detail -> menu popover.
        if CommandLine.arguments.contains("--uitest") {
            let args = CommandLine.arguments
            if let idx = args.firstIndex(of: "--uitest"), args.count > idx + 1 {
                let added = SelfTest.importIntoLibrary(fixtures: URL(fileURLWithPath: args[idx + 1]))
                NSLog("CedarNotes --uitest: seeded \(added) meeting(s)")
                // Seeding bypasses AppState, so pull the fresh rows in before
                // any screenshot proves the list renders.
                AppState.shared.reloadMeetings()
            }
            NSApp.setActivationPolicy(.regular)
            let window = NSWindow(
                contentRect: NSRect(x: 160, y: 120, width: 980, height: 640),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "CedarNotes"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                window.contentView = NSHostingView(rootView: ContentView().environmentObject(AppState.shared))
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 9) {
                if let meeting = AppState.shared.meetings.sorted(by: { $0.startedAt > $1.startedAt }).first {
                    window.contentView = NSHostingView(rootView: MeetingDetailView(meeting: meeting).environmentObject(AppState.shared))
                    window.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 17) {
                window.setContentSize(NSSize(width: 380, height: 560))
                window.contentView = NSHostingView(
                    rootView: MenuBarView().environmentObject(AppState.shared).frame(width: 380, height: 560)
                )
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}
