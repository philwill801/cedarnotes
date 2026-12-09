import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Images on a call's note (whiteboards, slides, screenshots). Stored in this app's
// folder on this Mac, not encrypted (the call recordings are; these are not).

enum ImageAttachments {
    static let allowed: Set<String> = ["png", "jpg", "jpeg", "heic", "gif", "tiff", "webp"]

    static func folder(meetingId: Int64, base: URL = Database.storageDirectory()) -> URL {
        base.appendingPathComponent("images", isDirectory: true).appendingPathComponent("meeting-\(meetingId)", isDirectory: true)
    }

    static func isAllowed(_ url: URL) -> Bool { allowed.contains(url.pathExtension.lowercased()) }

    /// A file name that does not clash with the ones already there.
    static func uniqueName(_ wanted: String, existing: [String]) -> String {
        guard existing.contains(wanted) else { return wanted }
        let ext = (wanted as NSString).pathExtension
        let stem = (wanted as NSString).deletingPathExtension
        var n = 2
        while existing.contains(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)") { n += 1 }
        return ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
    }

    static func list(meetingId: Int64, base: URL = Database.storageDirectory()) -> [URL] {
        let dir = folder(meetingId: meetingId, base: base)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.sorted().map { dir.appendingPathComponent($0) }.filter(isAllowed)
    }

    @discardableResult
    static func add(_ source: URL, meetingId: Int64, base: URL = Database.storageDirectory()) -> URL? {
        guard isAllowed(source) else { return nil }
        let dir = folder(meetingId: meetingId, base: base)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let existing = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            let dest = dir.appendingPathComponent(uniqueName(source.lastPathComponent, existing: existing))
            try FileManager.default.copyItem(at: source, to: dest)
            return dest
        } catch { return nil }
    }

    static func addPNG(_ data: Data, meetingId: Int64, base: URL = Database.storageDirectory()) -> URL? {
        let dir = folder(meetingId: meetingId, base: base)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let existing = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            let dest = dir.appendingPathComponent(uniqueName("Pasted image.png", existing: existing))
            try data.write(to: dest)
            return dest
        } catch { return nil }
    }

    static func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }
    static func removeAll(meetingId: Int64) { try? FileManager.default.removeItem(at: folder(meetingId: meetingId)) }

    static func tests() -> [(String, Bool)] {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("cn-img-\(UUID().uuidString)")
        let src = base.appendingPathComponent("src"); try? FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        let a = src.appendingPathComponent("board.png"); try? Data([1, 2, 3]).write(to: a)
        let t = src.appendingPathComponent("notes.txt"); try? Data([1]).write(to: t)
        let first = add(a, meetingId: 5, base: base)
        let second = add(a, meetingId: 5, base: base)
        let text = add(t, meetingId: 5, base: base)
        let pasted = addPNG(Data([9]), meetingId: 5, base: base)
        let listed = list(meetingId: 5, base: base).map { $0.lastPathComponent }
        let other = list(meetingId: 6, base: base)
        if let f = first { remove(f) }
        let after = list(meetingId: 5, base: base).count
        try? FileManager.default.removeItem(at: base)
        return [
            ("Images: a picture is copied in, a same-named one gets a new name", first?.lastPathComponent == "board.png" && second?.lastPathComponent == "board 2.png"),
            ("Images: non-image files are refused", text == nil),
            ("Images: pasted image is saved and all are listed in order", pasted != nil && listed == ["Pasted image.png", "board 2.png", "board.png"]),
            ("Images: other calls have none, and removing one removes only it", other.isEmpty && after == 2),
            ("Images: unique name keeps the extension", uniqueName("a.jpg", existing: ["a.jpg", "a 2.jpg"]) == "a 3.jpg"),
        ]
    }
}

struct ImageAttachmentsSection: View {
    let meeting: Meeting
    @State private var files: [URL] = []
    @State private var preview: URL?
    var body: some View {
        DisclosureGroup("Images (\(files.count))") {
            VStack(alignment: .leading, spacing: 8) {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(files, id: \.self) { u in
                            VStack {
                                if let img = NSImage(contentsOf: u) {
                                    Image(nsImage: img).resizable().scaledToFill().frame(width: 110, height: 80).clipped()
                                        .cornerRadius(6).onTapGesture { NSWorkspace.shared.open(u) }
                                }
                                Button("Remove") { ImageAttachments.remove(u); reload() }.controlSize(.mini)
                            }
                        }
                    }
                }
                HStack {
                    Button("Add images…") {
                        let p = NSOpenPanel(); p.allowsMultipleSelection = true
                        p.allowedContentTypes = [.image]
                        if p.runModal() == .OK { for u in p.urls { ImageAttachments.add(u, meetingId: meeting.id) }; reload() }
                    }
                    Button("Paste image") {
                        if let img = NSImage(pasteboard: NSPasteboard.general), let tiff = img.tiffRepresentation,
                           let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
                            ImageAttachments.addPNG(png, meetingId: meeting.id); reload()
                        }
                    }
                }
                .controlSize(.small)
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .onAppear { reload() }
    }
    private func reload() { files = ImageAttachments.list(meetingId: meeting.id) }
}
