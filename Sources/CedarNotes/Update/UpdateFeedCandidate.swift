import CryptoKit
import Foundation

/// Only the owner's pinned GitHub Latest endpoint, with one exact asset and
/// GitHub's published SHA-256. The old permissive parser is never used to install.
enum UpdateFeedCandidate {
    struct Build: Equatable {
        let tag: String
        let version: String
        let url: URL
        let sha256: String
        let size: Int
    }
    enum Result: Equatable { case notNewer, blocked(String), ready(Build) }
    enum Failure: Error { case archive, signature, version, architecture }
    static let feed = URL(string: "https://api.github.com/repos/philwill801/cedarnotes/releases/latest")!
    static let sizeLimit = 80 * 1024 * 1024

    static func classify(_ bytes: Data, isNewer: (String) -> Bool) -> Result {
        guard bytes.count <= 512 * 1024, let body = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let tag = body["tag_name"] as? String, tag.range(of: #"^v[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}$"#, options: .regularExpression)?.upperBound == tag.endIndex,
              (body["draft"] as? Bool) == false, (body["prerelease"] as? Bool) == false else {
            return .blocked("GitHub did not return a regular CedarNotes release.")
        }
        let version = String(tag.dropFirst())
        guard isNewer(version) else { return .notNewer }
        let name = "cedarnotes-\(tag).zip"
        let dest = URL(string: "https://github.com/philwill801/cedarnotes/releases/download/\(tag)/\(name)")!
        let matches = (body["assets"] as? [[String:Any]] ?? []).filter { ($0["name"] as? String) == name }
        guard matches.count == 1, let asset = matches.first,
              asset["browser_download_url"] as? String == dest.absoluteString,
              let digest = asset["digest"] as? String, digest.utf8.count == 71, digest.hasPrefix("sha256:"),
              digest.dropFirst(7).allSatisfy({ "0123456789abcdef".contains($0) }),
              let size = asset["size"] as? Int, size > 1_000, size <= sizeLimit else {
            return .blocked("The release does not have exactly one verifiable CedarNotes installer. Nothing was changed.")
        }
        return .ready(Build(tag: tag, version: version, url: dest, sha256: String(digest.dropFirst(7)), size: size))
    }

    static func verifiedAsset(_ path: URL, build: Build) -> Bool {
        guard let info = try? path.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink == false, info.fileSize == build.size,
              build.size <= sizeLimit, let bytes = try? Data(contentsOf: path, options: .mappedIfSafe) else { return false }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == build.sha256
    }

    static let allowedBundleFiles: Set<String> = ["Contents/Info.plist", "Contents/MacOS/CedarNotes",
        "Contents/_CodeSignature/CodeResources", "Contents/Resources/diarize.py", "Contents/Resources/setup-diarization.sh", "Contents/Resources/AppIcon.icns"]
    private static let allowedDirectories: Set<String> = ["", "Contents", "Contents/MacOS", "Contents/_CodeSignature", "Contents/Resources"]

    static func allowedZIPEntries(_ lines: [String]) -> Bool {
        guard !lines.isEmpty, lines.count <= 25, Set(lines).count == lines.count else { return false }
        for line in lines {
            let prefix = line.hasPrefix("__MACOSX/") ? "__MACOSX/" : ""
            if line == "__MACOSX/" { continue }
            let body = String(line.dropFirst(prefix.count))
            guard body.hasPrefix("CedarNotes.app/") else { return false }
            let relative = String(body.dropFirst("CedarNotes.app/".count))
            if body.hasSuffix("/") {
                let dir = relative.isEmpty ? "" : String(relative.dropLast())
                if !allowedDirectories.contains(dir) { return false }
            } else if prefix.isEmpty {
                if !allowedBundleFiles.contains(relative) { return false }
            } else {
                let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
                guard let leaf = parts.last, leaf.hasPrefix("._"),
                      allowedBundleFiles.contains((parts.dropLast().map(String.init) + [String(leaf.dropFirst(2))]).joined(separator: "/")) else { return false }
            }
        }
        return lines.contains("CedarNotes.app/Contents/MacOS/CedarNotes")
    }

    static func prepare(_ zip: URL, build: Build, out: URL) throws -> URL {
        guard verifiedAsset(zip, build: build), let listing = command("/usr/bin/zipinfo", ["-1",zip.path]),
              allowedZIPEntries(listing.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)),
              command("/usr/bin/ditto", ["-x","-k",zip.path,out.path]) != nil else { throw Failure.archive }
        let app = out.appendingPathComponent("CedarNotes.app", isDirectory: true)
        let bin = app.appendingPathComponent("Contents/MacOS/CedarNotes")
        let fm = FileManager.default
        let flags: Set<URLResourceKey> = [.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey]
        guard let all = fm.enumerator(at: app, includingPropertiesForKeys: Array(flags)) else { throw Failure.archive }
        var files = Set<String>()
        let appPrefix = app.path + "/"
        for case let file as URL in all {
            guard file.path.hasPrefix(appPrefix) else { throw Failure.archive }
            let relative = String(file.path.dropFirst(appPrefix.count)), values = try file.resourceValues(forKeys: flags)
            guard values.isSymbolicLink == false else { throw Failure.archive }
            if values.isDirectory == true {
                guard allowedDirectories.contains(relative) else { throw Failure.archive }
            } else {
                guard values.isRegularFile == true, allowedBundleFiles.contains(relative), files.insert(relative).inserted else { throw Failure.archive }
            }
        }
        guard allowedBundleFiles.subtracting(["Contents/Resources/AppIcon.icns"]).isSubset(of: files),
              fm.isExecutableFile(atPath: bin.path) else { throw Failure.archive }
        guard let plist = Bundle(url: app)?.infoDictionary,
              plist["CFBundleIdentifier"] as? String == "com.cedarnotes.app", plist["CFBundleShortVersionString"] as? String == build.version,
              plist["CFBundleExecutable"] as? String == "CedarNotes" else { throw Failure.version }
        #if arch(arm64)
        let required = "arm64"
        #else
        let required = "x86_64"
        #endif
        guard let arches = command("/usr/bin/lipo", ["-archs",bin.path]), arches.split(whereSeparator: { $0.isWhitespace }).contains(Substring(required)) else { throw Failure.architecture }
        guard command("/usr/bin/codesign", ["--verify","--deep","--strict",app.path]) != nil,
              let requirement = command("/usr/bin/codesign", ["-d","-r-",app.path]),
              requirement.components(separatedBy: .newlines).contains("designated => identifier \"com.cedarnotes.app\"") else { throw Failure.signature }
        return app
    }

    private static func command(_ path: String, _ arguments: [String]) -> String? {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return nil }
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 && bytes.count <= 128 * 1024 ? String(data: bytes, encoding: .utf8) : nil
    }
}
