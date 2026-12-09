import SwiftUI
import AVFoundation
import AppKit

// Playback and export of a call's kept recording (stored encrypted on this Mac).

enum AudioParts {
    /// The call's recordings in order: the first one, then parts added by Resume.
    /// Names are the .wav paths (the files on disk end in .wav or .wav.enc).
    static func parts(meetingId: Int64, in dir: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let prefix = "meeting-\(meetingId)"
        var wavs = Set<String>()
        for n in names {
            var base = n
            if base.hasSuffix(".enc") { base = String(base.dropLast(4)) }
            guard base.hasSuffix(".wav") else { continue }
            if base == prefix + ".wav" || (base.hasPrefix(prefix + "-part") && !base.contains("diarization")) { wavs.insert(base) }
        }
        return wavs.sorted { a, b in
            if a == prefix + ".wav" { return true }
            if b == prefix + ".wav" { return false }
            return a < b
        }.map { dir.appendingPathComponent($0) }
    }

    static func tests() -> [(String, Bool)] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cn-audio-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in ["meeting-7.wav.enc", "meeting-7-part200.wav.enc", "meeting-7-part100.wav", "meeting-7-diarization.json", "meeting-70.wav.enc", "meeting-8.wav"] {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data())
        }
        let p = parts(meetingId: 7, in: dir).map { $0.lastPathComponent }
        try? FileManager.default.removeItem(at: dir)
        return [
            ("Audio: parts are listed first recording then later parts in order", p == ["meeting-7.wav", "meeting-7-part100.wav", "meeting-7-part200.wav"]),
            ("Audio: other calls (including 70) are not mixed in", !p.contains("meeting-70.wav") && !p.contains("meeting-8.wav")),
        ]
    }
}

@MainActor
final class AudioPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var playing: URL?
    private var player: AVAudioPlayer?
    private var temp: URL?

    func toggle(_ wav: URL) {
        if playing == wav { stop(); return }
        stop()
        guard let plain = AudioVault.plaintextURL(for: wav), let p = try? AVAudioPlayer(contentsOf: plain) else { return }
        if plain != wav { temp = plain }
        p.delegate = self
        p.play()
        player = p
        playing = wav
    }

    func stop() {
        player?.stop(); player = nil; playing = nil
        if let t = temp { AudioVault.removeTemp(t); temp = nil }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }

    func export(_ wav: URL) {
        guard let plain = AudioVault.plaintextURL(for: wav) else { return }
        defer { if plain != wav { AudioVault.removeTemp(plain) } }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = wav.lastPathComponent
        if panel.runModal() == .OK, let dest = panel.url {
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: plain, to: dest)
        }
    }
}

struct AudioDetailSection: View {
    let meeting: Meeting
    @StateObject private var player = AudioPlayer()
    var body: some View {
        let parts = AudioParts.parts(meetingId: meeting.id, in: Database.audioDirectory())
        if !parts.isEmpty, meeting.status == "done" {
            DisclosureGroup("Recording (kept encrypted on this Mac)") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { i, url in
                        HStack {
                            Text(parts.count > 1 ? "Part \(i + 1)" : "Full call").font(.callout)
                            Button(player.playing == url ? "Stop" : "Play") { player.toggle(url) }.controlSize(.small)
                            Button("Export…") { player.export(url) }.controlSize(.small)
                        }
                    }
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .onDisappear { player.stop() }
        }
    }
}
