import Foundation

/// Timestamped launch log at ~/Library/Logs/CedarNotes/launch.log, mirrored to
/// NSLog. Exists so a first-launch hang can be diagnosed from a file the user
/// can send back.
enum LaunchLog {
    private static let fileURL: URL = {
        let dir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Logs/CedarNotes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("launch.log")
    }()

    private static let queue = DispatchQueue(label: "cedarnotes.launchlog")

    static func log(_ message: String) {
        NSLog("CedarNotes: \(message)")
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        queue.async {
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: fileURL)
            }
        }
    }
}
