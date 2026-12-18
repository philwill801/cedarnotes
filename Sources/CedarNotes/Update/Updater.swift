import Foundation
import SwiftUI
import AppKit

/// User-initiated checks against the pinned official GitHub release feed.
/// No periodic checks, re-signing, permission resets or discarded rollback app.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    static let repo = "philwill801/cedarnotes"
    static let bundleId = "com.cedarnotes.app"

    /// The single page the release-notes entry points are allowed to open.
    static let releasesIndexURL = URL(string: "https://github.com/philwill801/cedarnotes/releases")!

    enum Phase: Equatable {
        case idle, checking, upToDate, preparing, installing
        case available(version: String)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    private var candidate: UpdateFeedCandidate.Build?
    private let network = URLSession(configuration: .ephemeral)
    var canInstall: Bool {
        if case .available = phase { return candidate != nil }
        return false
    }
    static var previousAppURL: URL { UpdateSwapScript.rollbackFolder(for: Bundle.main.bundleURL).appendingPathComponent("CedarNotes.app", isDirectory: true) }

    /// Version of the running app, e.g. "1.1.4".
    static var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "unknown"
    }

    var statusText: String {
        switch phase {
        case .idle: return "Version \(Self.currentVersion)"
        case .checking: return "Checking for updates…"
        case .upToDate: return "Version \(Self.currentVersion) · up to date"
        case .available(let v): return "Version \(Self.currentVersion) · v\(v) is available"
        case .preparing: return "Downloading and verifying the update…"
        case .installing: return "Installing. The previous app will be kept."
        case .failed(let message): return message
        }
    }

    func check() async {
        switch phase { case .checking, .preparing, .installing: return; default: break }
        phase = .checking
        candidate = nil
        var request = URLRequest(url: UpdateFeedCandidate.feed, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("CedarNotes/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, raw) = try await network.data(for: request)
            guard let reply = raw as? HTTPURLResponse, reply.statusCode == 200, reply.url == UpdateFeedCandidate.feed else {
                phase = .failed("GitHub could not check for updates. Nothing was changed."); return
            }
            switch UpdateFeedCandidate.classify(data, isNewer: { Self.isNewer($0, than: Self.currentVersion) }) {
            case .notNewer: phase = .upToDate
            case .blocked(let message): phase = .failed(message)
            case .ready(let build): candidate = build; phase = .available(version: build.version)
            }
        } catch { phase = .failed("Could not check GitHub. Nothing was changed.") }
    }

    func install() async {
        guard canInstall, let build = candidate else { return }
        let state = AppState.shared, fm = FileManager.default
        guard state.startupLibraryReady, state.canBackUpLibrary else {
            phase = .failed("Open your library and finish current work before installing."); return
        }
        guard !fm.fileExists(atPath: Self.previousAppURL.deletingLastPathComponent().path) else {
            phase = .failed("A previous CedarNotes app is still saved. Review it using Show Previous App before another update."); return
        }
        let old = Bundle.main.bundleURL
        guard fm.isWritableFile(atPath: old.deletingLastPathComponent().path) else {
            phase = .failed("CedarNotes cannot replace the app in this folder. Nothing was changed."); return
        }
        let prompt = NSAlert()
        prompt.messageText = "Install CedarNotes v\(build.version)?"
        prompt.informativeText = "CedarNotes will close and reopen. The previous app is kept beside it in a rollback folder. If the existing library key needs authorization, respond only to the prompt from macOS."
        prompt.addButton(withTitle: "Install Update")
        prompt.addButton(withTitle: "Cancel")
        guard prompt.runModal() == .alertFirstButtonReturn, state.takeLibraryBackupLock() else { return }
        var launched = false
        let work = fm.temporaryDirectory.appendingPathComponent("cedarnotes-verified-update-\(UUID().uuidString)", isDirectory: true)
        defer {
            if !launched {
                state.releaseLibraryBackupLock()
                try? fm.removeItem(at: work)
            }
        }
        phase = .preparing
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let request = URLRequest(url: build.url, timeoutInterval: 60)
            let (temp, raw) = try await network.download(for: request)
            guard let response = raw as? HTTPURLResponse, response.statusCode == 200,
                  let landed = response.url, landed.scheme == "https", landed.user == nil, landed.password == nil,
                  ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(landed.host ?? "") else { throw UpdateFeedCandidate.Failure.archive }
            let zip = work.appendingPathComponent("update.zip")
            try fm.moveItem(at: temp, to: zip)
            let out = work.appendingPathComponent("out", isDirectory: true)
            try fm.createDirectory(at: out, withIntermediateDirectories: false)
            let staged = try await Task.detached(priority: .utility) {
                try UpdateFeedCandidate.prepare(zip, build: build, out: out)
            }.value
            guard state.startupLibraryReady, state.recording == .idle else { throw UpdateFeedCandidate.Failure.archive }
            let log = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/CedarNotes-update.log")
            try fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
            let script = work.appendingPathComponent("swap.sh")
            try Self.swapScript(pid: ProcessInfo.processInfo.processIdentifier, newApp: staged.path, target: old.path, log: log.path)
                .write(to: script, atomically: true, encoding: .utf8)
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/bash")
            helper.arguments = [script.path]
            helper.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin", "HOME":fm.homeDirectoryForCurrentUser.path]
            helper.standardInput = FileHandle.nullDevice
            try helper.run()
            launched = true
            phase = .installing
            NSApp.terminate(nil)
        } catch {
            phase = .failed("CedarNotes could not verify or stage the update. The installed app and library were not changed.")
        }
    }

    // MARK: - Pure helpers (covered by --updater-test)

    /// True when `a` is a newer dotted version than `b`. Accepts a leading "v".
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            var t = s.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("v") || t.hasPrefix("V") { t.removeFirst() }
            return t.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0
            let q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    struct Release: Equatable {
        let version: String
        let tag: String
        let zipURL: URL
        let notes: String
        let pageURL: URL?
    }

    /// Parses the GitHub "latest release" JSON. Returns nil if there is no zip asset.
    static func parseRelease(_ data: Data) -> Release? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String,
              (obj["draft"] as? Bool) != true,
              (obj["prerelease"] as? Bool) != true,
              let assets = obj["assets"] as? [[String: Any]] else { return nil }
        for a in assets {
            if let name = a["name"] as? String, name.lowercased().hasSuffix(".zip"),
               let urlStr = a["browser_download_url"] as? String,
               let url = URL(string: urlStr), url.scheme == "https",
               url.host == "github.com" {
                var v = tag
                if v.hasPrefix("v") { v.removeFirst() }
                return Release(version: v, tag: tag, zipURL: url,
                               notes: (obj["body"] as? String) ?? "",
                               pageURL: (obj["html_url"] as? String).flatMap(URL.init(string:)))
            }
        }
        return nil
    }

    static func swapScript(pid: Int32, newApp: String, target: String, log: String) -> String {
        UpdateSwapScript.render(pid: pid, newApp: newApp, target: target, log: log, bundleId: bundleId)
    }

    // MARK: - Utilities used only by the explicit --updater-install-test CLI

    static func findApp(in dir: URL) -> URL? {
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else { return nil }
        for case let u as URL in en where u.lastPathComponent == "CedarNotes.app" { return u }
        return nil
    }

    @discardableResult
    static func run(_ exe: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// CI window test: shows the notice state without the network.
    func debugForceAvailable() {
        phase = .available(version: "9.9.9")
    }
}

/// Small, reusable version + release notes strip (menu bar popover and main window).
struct UpdateStrip: View {
    @ObservedObject private var updater = Updater.shared
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(updater.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if updater.canInstall {
                    Button("Update Now…") { Task { await updater.install() } }
                        .fixedSize(horizontal: true, vertical: false)
                } else {
                    Button("Check for Updates") { Task { await updater.check() } }
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(updater.phase == .checking || updater.phase == .preparing || updater.phase == .installing)
                }
                Button("Release Notes…") { UpdateMenu.shared.openReleaseNotes() }
                    .fixedSize(horizontal: true, vertical: false)
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}


/// "Release Notes…" in the app menu: confirms first, then opens the pinned
/// releases index in the browser. Never downloads or installs anything itself.
@MainActor
final class UpdateMenu: NSObject {
    static let shared = UpdateMenu()
    private var keeper: Timer?

    /// SwiftUI can rebuild the main menu after launch and drop added items, so
    /// put them back whenever they are missing.
    func keepInstalled() {
        install()
        guard keeper == nil else { return }
        keeper = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { UpdateMenu.shared.install() }
        }
    }

    func install() {
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else { return }
        if !appMenu.items.contains(where: { $0.action == #selector(UpdateMenu.openReleaseNotes) }) {
            let item = NSMenuItem(title: "Release Notes…", action: #selector(UpdateMenu.openReleaseNotes), keyEquivalent: "")
            item.target = self
            appMenu.insertItem(item, at: min(1, appMenu.items.count))
        }
        if !appMenu.items.contains(where: { $0.action == #selector(UpdateMenu.checkForUpdates) }) {
            let item = NSMenuItem(title: "Check for Updates…", action: #selector(UpdateMenu.checkForUpdates), keyEquivalent: "")
            item.target = self
            appMenu.insertItem(item, at: min(2, appMenu.items.count))
        }
        if FileManager.default.fileExists(atPath: Updater.previousAppURL.path),
           !appMenu.items.contains(where: { $0.action == #selector(UpdateMenu.showPreviousApp) }) {
            let item = NSMenuItem(title: "Show Previous App", action: #selector(UpdateMenu.showPreviousApp), keyEquivalent: "")
            item.target = self
            appMenu.insertItem(item, at: min(3, appMenu.items.count))
        }
        if !appMenu.items.contains(where: { $0.action == #selector(UpdateMenu.resetLayout) }) {
            let reset = NSMenuItem(title: "Reset Window Layout", action: #selector(UpdateMenu.resetLayout), keyEquivalent: "")
            reset.target = self
            appMenu.insertItem(reset, at: min(2, appMenu.items.count))
        }
    }

    @objc func checkForUpdates() {
        Task {
            let updater = Updater.shared
            await updater.check()
            let alert = NSAlert()
            alert.messageText = updater.statusText
            if updater.canInstall { alert.addButton(withTitle: "Review Update…") }
            alert.addButton(withTitle: "Close")
            if alert.runModal() == .alertFirstButtonReturn, updater.canInstall { await updater.install() }
        }
    }

    @objc func showPreviousApp() {
        guard FileManager.default.fileExists(atPath: Updater.previousAppURL.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([Updater.previousAppURL])
    }

    /// Forgets any saved window or split-view geometry and puts the window back at a normal size, centered.
    @objc func resetLayout() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("NSWindow Frame") || key.hasPrefix("NSSplitView") || key.hasPrefix("NSNavigationSplitView") || key.hasPrefix("NSToolbar") {
            defaults.removeObject(forKey: key)
        }
        guard let w = NSApp.windows.first(where: { $0.title == "CedarNotes" && $0.canBecomeMain }) ?? NSApp.mainWindow,
              let vf = (w.screen ?? NSScreen.main)?.visibleFrame else { return }
        if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        let width = min(1100, vf.width - 40), height = min(760, vf.height - 40)
        let frame = NSRect(x: vf.midX - width / 2, y: vf.midY - height / 2, width: width, height: height)
        w.setFrame(frame, display: true, animate: true)
    }

    /// The Release Notes menu item offers a browser link, never an install.
    @objc func openReleaseNotes() {
        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        alert.messageText = "Open CedarNotes release notes?"
        alert.informativeText = "You have version \(Updater.currentVersion). This opens the CedarNotes releases page in your browser. CedarNotes will not download or install anything."
        alert.addButton(withTitle: "Open Release Notes")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(Updater.releasesIndexURL)
        }
    }
}
