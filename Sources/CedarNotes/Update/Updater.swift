import Foundation
import SwiftUI
import AppKit

/// In-app updates from GitHub Releases (philwill801/cedarnotes). No account, no
/// subscription. The only network call is a read of the public releases API,
/// plus the download of the release zip when the user presses "Update now".
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    static let repo = "philwill801/cedarnotes"
    static let bundleId = "com.cedarnotes.app"

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(version: String)
        case downloading
        case installing
        case failed(String)
    }

    struct Release: Equatable {
        let version: String
        let tag: String
        let zipURL: URL
        let notes: String
        let pageURL: URL?
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var latest: Release?
    @Published private(set) var lastChecked: Date?

    /// Version of the running app, e.g. "0.5.0".
    static var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "unknown"
    }

    var updateAvailable: Bool {
        if case .available = phase { return true }
        return false
    }

    var statusText: String {
        switch phase {
        case .idle: return "Version \(Self.currentVersion)"
        case .checking: return "Version \(Self.currentVersion) · checking for updates…"
        case .upToDate: return "Version \(Self.currentVersion) · up to date"
        case .available(let v): return "Version \(Self.currentVersion) · v\(v) is available"
        case .downloading: return "Downloading the update…"
        case .installing: return "Installing. CedarNotes will reopen on its own."
        case .failed(let m): return "Update problem: \(m)"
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

    /// Shell script that waits for the app to quit, swaps the bundle, clears
    /// quarantine, re-signs ad hoc, resets the permissions that no longer match
    /// the new unsigned build, and reopens the app.
    static func swapScript(pid: Int32, newApp: String, target: String, log: String) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return """
        #!/bin/bash
        exec >> \(q(log)) 2>&1
        echo "== update $(date)"
        for i in $(seq 1 100); do
          kill -0 \(pid) 2>/dev/null || break
          sleep 0.3
        done
        NEW=\(q(newApp))
        TARGET=\(q(target))
        BACKUP="${TARGET}.old-update"
        # Old builds were signed by code hash, so their permission entries stop
        # matching after any update. Builds signed with the fixed requirement keep them.
        STABLE_OLD=no
        if codesign -d -r- "$TARGET" 2>&1 | grep -q 'designated => identifier "\(bundleId)"'; then STABLE_OLD=yes; fi
        rm -rf "$BACKUP"
        if [ -e "$TARGET" ]; then mv "$TARGET" "$BACKUP" || { echo "cannot move old app"; exit 1; }; fi
        if ! cp -R "$NEW" "$TARGET"; then
          echo "copy failed, restoring"
          rm -rf "$TARGET"
          [ -e "$BACKUP" ] && mv "$BACKUP" "$TARGET"
          [ -z "$CEDARNOTES_NO_OPEN" ] && open "$TARGET"
          exit 1
        fi
        xattr -cr "$TARGET" || true
        codesign --force --deep --sign - -r='designated => identifier "\(bundleId)"' "$TARGET" || true
        if [ -z "$CEDARNOTES_NO_TCC" ] && [ "$STABLE_OLD" != "yes" ]; then
          for s in ScreenCapture Microphone SpeechRecognition Accessibility; do
            tccutil reset $s \(bundleId) || true
          done
        fi
        rm -rf "$BACKUP"
        echo "swapped ok"
        [ -z "$CEDARNOTES_NO_OPEN" ] && open "$TARGET"
        exit 0
        """.replacingOccurrences(of: "\\(bundleId)", with: Updater.bundleId)
    }

    /// CI window test: shows the "update available" state without the network.
    func debugForceAvailable() {
        let rel = Release(version: "9.9.9", tag: "v9.9.9", zipURL: URL(string: "https://github.com/philwill801/cedarnotes/releases/download/v9.9.9/x.zip")!, notes: "", pageURL: nil)
        latest = rel
        phase = .available(version: rel.version)
    }

    // MARK: - Check

    private var autoTimer: Timer?

    /// Quiet check at launch and then daily while the app stays open.
    func startAutoChecks() {
        guard autoTimer == nil else { return }
        Task { await check(userInitiated: false) }
        autoTimer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { _ in
            Task { @MainActor in await Updater.shared.check(userInitiated: false) }
        }
    }

    func check(userInitiated: Bool = true) async {
        switch phase {
        case .downloading, .installing, .checking: return
        default: break
        }
        let previous = phase
        phase = .checking
        do {
            let url = URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("CedarNotes/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                throw UpdateError.msg("GitHub answered with an error. Try again in a minute.")
            }
            guard let rel = Self.parseRelease(data) else {
                throw UpdateError.msg("The newest release has no downloadable app.")
            }
            lastChecked = Date()
            latest = rel
            phase = Self.isNewer(rel.version, than: Self.currentVersion) ? .available(version: rel.version) : .upToDate
        } catch {
            if userInitiated {
                phase = .failed(Self.describe(error))
            } else {
                // Silent background check: keep whatever we knew before.
                phase = (previous == .checking) ? .idle : previous
            }
        }
    }

    // MARK: - Install

    func installLatest() async {
        guard case .available = phase, let rel = latest else { return }
        phase = .downloading
        do {
            let work = FileManager.default.temporaryDirectory
                .appendingPathComponent("cedarnotes-update-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

            var req = URLRequest(url: rel.zipURL, timeoutInterval: 120)
            req.setValue("CedarNotes/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
            let (tmp, resp) = try await URLSession.shared.download(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                throw UpdateError.msg("The download failed. Try again in a minute.")
            }
            let zip = work.appendingPathComponent("update.zip")
            try FileManager.default.moveItem(at: tmp, to: zip)

            phase = .installing
            let out = work.appendingPathComponent("out")
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let unzip = try Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path])
            guard unzip == 0 else { throw UpdateError.msg("The download could not be unpacked.") }

            guard let newApp = Self.findApp(in: out) else {
                throw UpdateError.msg("The download did not contain CedarNotes.app.")
            }
            // Sanity: right app, right version, runs on this Mac.
            let plist = newApp.appendingPathComponent("Contents/Info.plist")
            guard let info = NSDictionary(contentsOf: plist),
                  info["CFBundleIdentifier"] as? String == Self.bundleId else {
                throw UpdateError.msg("The download is not CedarNotes.")
            }
            let newVersion = info["CFBundleShortVersionString"] as? String ?? ""
            guard Self.isNewer(newVersion, than: Self.currentVersion) else {
                throw UpdateError.msg("The download is not newer than this version.")
            }
            _ = try Self.run("/usr/bin/xattr", ["-cr", newApp.path])

            let target = Bundle.main.bundleURL
            let parent = target.deletingLastPathComponent().path
            guard FileManager.default.isWritableFile(atPath: parent) else {
                // Cannot replace in place: show the new app so it can be dragged over.
                NSWorkspace.shared.activateFileViewerSelecting([newApp])
                throw UpdateError.msg("CedarNotes can't replace itself in \(parent). The new version is shown in Finder: move it over the old one.")
            }

            let logURL = URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Logs/CedarNotes-update.log")
            try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let script = Self.swapScript(pid: ProcessInfo.processInfo.processIdentifier,
                                         newApp: newApp.path, target: target.path, log: logURL.path)
            let scriptURL = work.appendingPathComponent("swap.sh")
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [scriptURL.path]
            p.standardInput = FileHandle.nullDevice
            try p.run()
            // Give the script a moment to start, then quit so it can swap us out.
            try? await Task.sleep(nanoseconds: 600_000_000)
            NSApp.terminate(nil)
        } catch {
            phase = .failed(Self.describe(error))
        }
    }

    // MARK: - Utilities

    enum UpdateError: Error { case msg(String) }

    static func describe(_ error: Error) -> String {
        if case UpdateError.msg(let m) = error { return m }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return "No internet connection to GitHub." }
        return ns.localizedDescription
    }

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
}

/// Small, reusable version + update strip (menu bar popover and main window).
struct UpdateStrip: View {
    @ObservedObject private var updater = Updater.shared
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(updater.statusText)
                    .font(.caption)
                    .foregroundStyle(isProblem ? Color.red : Color.secondary)
                    .lineLimit(3)
                Spacer(minLength: 4)
                switch updater.phase {
                case .available:
                    Button("Update now") { Task { await updater.installLatest() } }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                case .downloading, .installing, .checking:
                    ProgressView().controlSize(.small)
                default:
                    Button("Check for updates") { Task { await updater.check() } }
                        .controlSize(.small)
                }
            }
            if updater.updateAvailable {
                Text("CedarNotes will quit, swap in the new version and reopen. Because the app is unsigned, macOS will ask you to allow Screen Recording, Microphone, Speech and Accessibility again.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var isProblem: Bool {
        if case .failed = updater.phase { return true }
        return false
    }
}


/// "Check for Updates…" in the app menu: checks now and answers in a dialog,
/// so the result never depends on the window layout.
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
        if !appMenu.items.contains(where: { $0.action == #selector(UpdateMenu.checkNow) }) {
            let item = NSMenuItem(title: "Check for Updates…", action: #selector(UpdateMenu.checkNow), keyEquivalent: "")
            item.target = self
            appMenu.insertItem(item, at: min(1, appMenu.items.count))
        }
        if !appMenu.items.contains(where: { $0.action == #selector(UpdateMenu.resetLayout) }) {
            let reset = NSMenuItem(title: "Reset Window Layout", action: #selector(UpdateMenu.resetLayout), keyEquivalent: "")
            reset.target = self
            appMenu.insertItem(reset, at: min(2, appMenu.items.count))
        }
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

    @objc func checkNow() {
        Task { @MainActor in
            let u = Updater.shared
            await u.check(userInitiated: true)
            let alert = NSAlert()
            alert.icon = NSApp.applicationIconImage
            switch u.phase {
            case .available(let v):
                alert.messageText = "CedarNotes \(v) is available"
                alert.informativeText = "You have \(Updater.currentVersion). CedarNotes will quit, swap in the new version and reopen. Because the app is unsigned, macOS will ask you to allow Screen Recording, Microphone, Speech and Accessibility again."
                alert.addButton(withTitle: "Update now")
                alert.addButton(withTitle: "Later")
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertFirstButtonReturn { await u.installLatest() }
            case .failed(let m):
                alert.messageText = "Could not check for updates"
                alert.informativeText = m
                alert.addButton(withTitle: "OK")
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            default:
                alert.messageText = "CedarNotes is up to date"
                alert.informativeText = "You have version \(Updater.currentVersion), the newest release."
                alert.addButton(withTitle: "OK")
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }
}
