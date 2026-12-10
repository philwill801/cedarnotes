import SwiftUI
import AppKit

@main
struct CedarNotesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState.shared

    init() {
        LaunchLog.log("app init")
        // Headless CI verification: these flags run checks and exit before any
        // UI or app state comes up.
        if SelfTest.invoked { SelfTest.run() }
        if SelfTest.splitTestInvoked { SelfTest.runSplitTest() }
        if SelfTest.transcribeTestInvoked { SelfTest.runTranscribeTest() }
        if SelfTest.summarizeTestInvoked { SelfTest.runSummarizeTest() }
        if SelfTest.askTestInvoked { SelfTest.runAskTest() }
        if SelfTest.retranscribeTestInvoked { SelfTest.runRetranscribeTest() }
        if SelfTest.analyzerTestInvoked { SelfTest.runAnalyzerTest() }
        if SelfTest.captureTestInvoked { SelfTest.runCaptureTest() }
        if SelfTest.calendarTestInvoked { SelfTest.runCalendarTest() }
        if SelfTest.speakerTagTestInvoked { SelfTest.runSpeakerTagTest() }
        if SelfTest.dbkeyTestInvoked { SelfTest.runDBKeyTest() }
        if SelfTest.updaterTestInvoked { SelfTest.runUpdaterTest() }
        if CommandLine.arguments.contains("--migration-data-check") { SelfTest.runMigrationDataCheck() }
        if let i = CommandLine.arguments.firstIndex(of: "--updater-install-test"), CommandLine.arguments.count > i + 2 {
            SelfTest.runUpdaterInstallTest(zip: CommandLine.arguments[i + 1], target: CommandLine.arguments[i + 2])
        }
        if CommandLine.arguments.contains("--features-test") { MainActor.assumeIsolated { FeatureTests.runAndExit() } }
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
    }

    private var menuBarSymbol: String {
        switch state.recording {
        case .idle: return "waveform"
        case .starting: return "ellipsis.circle"
        case .recording: return "dot.radiowaves.left.and.right"
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var hostedWindow: NSWindow?

    /// Hosts ContentView in a plain NSWindow; used by the CI --show-window
    /// and --uitest hooks (the Window scene stays uncreated until opened).
    func showHostedWindow() {
        if let w = hostedWindow, w.isVisible {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        // Forget any persisted window or split-view geometry (AppKit keeps it in
        // this app's defaults under NSWindow Frame / NSSplitView keys).
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("NSWindow Frame") || key.hasPrefix("NSSplitView") || key.hasPrefix("NSNavigationSplitView") || key.hasPrefix("NSToolbar") {
            LaunchLog.log("dropping saved geometry key: \(key)")
            defaults.removeObject(forKey: key)
        }
        let window = NSWindow(
            contentRect: NSRect(x: 180, y: 160, width: 980, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "CedarNotes"
        window.isReleasedWhenClosed = false
        // Do not let macOS restore an old saved frame (a past bug saved a huge,
        // off-screen one); this app always opens at a sane size on screen.
        window.isRestorable = false
        // The hosting view must not drive the window size: SwiftUI content that
        // grows (an update notice, long text) used to stretch the window off
        // the screen and block resizing.
        let hosting = NSHostingView(rootView: ContentView().environmentObject(AppState.shared))
        hosting.sizingOptions = []
        window.contentView = hosting
        window.contentMinSize = NSSize(width: 720, height: 480)
        window.contentMaxSize = NSSize(width: 100000, height: 100000)
        if let vf = (window.screen ?? NSScreen.main)?.visibleFrame {
            var f = window.frame
            f.size.width = min(f.size.width, vf.width)
            f.size.height = min(f.size.height, vf.height)
            f.origin.x = min(max(f.origin.x, vf.minX), vf.maxX - f.width)
            f.origin.y = min(max(f.origin.y, vf.minY), vf.maxY - f.height)
            window.setFrame(f, display: false)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        hostedWindow = window
        let keepOnScreen = { [weak window] in
            guard let w = window, !w.styleMask.contains(.fullScreen), let vf = (w.screen ?? NSScreen.main)?.visibleFrame else { return }
            var f = w.frame
            let tooBig = f.width > vf.width + 1 || f.height > vf.height + 1
            let off = f.maxY > vf.maxY + 1 || f.minX < vf.minX - 1 || f.maxX > vf.maxX + 1 || f.minY < vf.minY - 1
            guard tooBig || off else { return }
            f.size.width = min(f.width, vf.width)
            f.size.height = min(f.height, vf.height)
            f.origin.x = min(max(f.origin.x, vf.minX), vf.maxX - f.width)
            f.origin.y = min(max(f.origin.y, vf.minY), vf.maxY - f.height)
            w.setFrame(f, display: true)
        }
        keepOnScreen()
        for d in [1.0, 3.0] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak window] in if let w = window { LaunchLog.log("window frame after \(d)s: \(w.frame), screen: \(String(describing: w.screen?.visibleFrame))") } } }
        for d in [0.2, 0.8, 2.0] { DispatchQueue.main.asyncAfter(deadline: .now() + d, execute: keepOnScreen) }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in keepOnScreen() }
        // SwiftUI resets the minimum size when it lays out; set it again once shown.
        let applyMin = { [weak window] in
            window?.contentMinSize = NSSize(width: 720, height: 480)
            window?.minSize = NSSize(width: 720, height: 520)
        }
        applyMin()
        for d in [0.3, 1.0, 2.5] { DispatchQueue.main.asyncAfter(deadline: .now() + d, execute: applyMin) }
        // SwiftUI can reset it at any later layout; put it back whenever it drifts.
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak window] t in
            guard let w = window else { t.invalidate(); return }
            if w.contentMinSize.width < 600 { w.contentMinSize = NSSize(width: 720, height: 480) }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: window, queue: .main) { [weak window] _ in
            if let w = window, w.contentMinSize.width < 600 { w.contentMinSize = NSSize(width: 720, height: 480) }
        }
        LaunchLog.log("main window shown")
    }

    /// CI: the main window must stay on screen and resizable when the update
    /// notice appears, and the app menu must carry "Check for Updates…".
    func runWindowTest() {
        NSApp.setActivationPolicy(.regular)
        let longCall = CommandLine.arguments.contains("--long-call")
        if longCall {
            // Regression state: a finished call with a long transcript (700 lines)
            // opened in the main window.
            let dir = NSTemporaryDirectory() + "cedarnotes-longcall-\(getpid())"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            setenv("CEDARNOTES_DB_DIR", dir, 1)
            let id = Database.shared.createImportedMeeting(title: "Long investor call", appName: "Zoom",
                                                           startedAt: Date().addingTimeInterval(-4000), endedAt: Date().addingTimeInterval(-100))
            for i in 0..<700 {
                let you = i % 3 != 2
                Database.shared.addSegment(meetingId: id, t: TimeInterval(i * 4), channel: you ? "You" : (i % 2 == 0 ? "Chris Moody" : "Mandy Dhaliwal"),
                    text: you ? "And ultimately what matters is building a sustainable business and how businesses are bought is based off of cash flow, right? Line \(i)." : "Yeah.")
            }
            let longSummary = (0..<14).map { "- Decision \($0): we agreed to put a hard line in the sand on cash runway, revisit in three quarters, and keep the CEO transition plan on the table for the board." }.joined(separator: "\n")
            Database.shared.setSummary(meetingId: id, summary: "Summary\n" + longSummary)
            AppState.shared.reloadMeetings()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { AppState.shared.selectedMeetingId = id }
        }
        showHostedWindow()
        UpdateMenu.shared.keepInstalled()
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print(ok ? "PASS: \(name)" : "FAIL: \(name) \(detail)")
            if !ok { failures += 1 }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard let w = self.hostedWindow, let vf = (w.screen ?? NSScreen.main)?.visibleFrame else {
                print("FAIL: no window or screen"); exit(1)
            }
            print("INFO: screen visible frame \(vf), window frame at start \(w.frame)")
            Updater.shared.debugForceAvailable()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                let f = w.frame
                print("INFO: window frame with the update notice showing: \(f)")
                check("window stays inside the screen with the update notice", vf.insetBy(dx: -2, dy: -2).contains(f), "\(f) vs \(vf)")
                check("window is resizable with a minimum size", w.styleMask.contains(.resizable) && (w.contentMinSize.width >= 600 || w.minSize.width >= 600), "resizable=\(w.styleMask.contains(.resizable)) contentMin=\(w.contentMinSize) min=\(w.minSize)")
                let targetW = min(vf.width - 40, 1100), targetH = min(vf.height - 80, 700)
                w.setContentSize(NSSize(width: targetW, height: targetH))
                check("window can be made larger", abs(w.contentRect(forFrameRect: w.frame).width - targetW) < 2 && abs(w.contentRect(forFrameRect: w.frame).height - targetH) < 2, "\(w.frame)")
                w.setContentSize(NSSize(width: 800, height: 520))
                check("window can be made smaller", abs(w.contentRect(forFrameRect: w.frame).width - 800) < 2 && abs(w.contentRect(forFrameRect: w.frame).height - 520) < 2, "\(w.frame)")
                // Leave it at the smallest allowed size with the update notice showing: the screenshot
                // taken after this is the worst case for the sidebar layout.
                w.setContentSize(NSSize(width: 720, height: 480))
                let titles = NSApp.mainMenu?.items.first?.submenu?.items.map { $0.title } ?? []
                print("INFO: app menu: \(titles)")
                check("app menu has Check for Updates…", titles.contains("Check for Updates…"))
                check("app menu has Reset Window Layout", titles.contains("Reset Window Layout"))
                check("Check for Updates… sits right after About", titles.first?.hasPrefix("About") == true && titles.dropFirst().first == "Check for Updates…")
                print(failures == 0 ? "SELFTEST: ALL PASSED" : "SELFTEST: \(failures) CHECK(S) FAILED")
                // Leave the window up a moment so a screenshot can be taken.
                if longCall {
                    // Show the same call at a normal window size too.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { w.setContentSize(NSSize(width: 1000, height: 680)) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 9.0) { exit(failures == 0 ? 0 : 1) }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { exit(failures == 0 ? 0 : 1) }
                }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Dock click with no visible window reopens the main window.
        if !flag { showHostedWindow() }
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchLog.log("didFinishLaunching")
        if !CommandLine.arguments.contains(where: { $0.hasPrefix("--") }) {
            Updater.shared.startAutoChecks()
        }
        if CommandLine.arguments.contains("--window-test") { runWindowTest(); return }
        // Dock icon always visible while running so it's obvious the app is up;
        // the menu bar icon remains for quick access. The main window opens at
        // launch so there is always something visible.
        NSApp.setActivationPolicy(.regular)
        showHostedWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { UpdateMenu.shared.keepInstalled() }
        // One time: redo People/Companies for existing calls with the stricter filter.
        if !CommandLine.arguments.contains(where: { $0.hasPrefix("--") }), !UserDefaults.standard.bool(forKey: "cedarnotes.entities.v2") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                for m in Database.shared.meetings() {
                    EntityExtractor.refresh(meetingId: m.id, title: m.title)
                    await Task.yield()
                }
                UserDefaults.standard.set(true, forKey: "cedarnotes.entities.v2")
                AppState.shared.reloadMeetings()
            }
        }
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
