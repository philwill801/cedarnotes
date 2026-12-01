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
