import SwiftUI

/// CedarNotes visual identity: one accent, a stable speaker palette, shared pieces.
enum CedarTheme {
    /// Deep cedar green.
    static let accent = Color(red: 0.13, green: 0.42, blue: 0.28)
    static let accentSoft = accent.opacity(0.10)
    static let accentEdge = accent.opacity(0.30)

    /// Assigned to speakers by name hash, so a speaker keeps their color within a meeting.
    private static let speakerPalette: [Color] = [
        Color(red: 0.20, green: 0.45, blue: 0.85), // blue
        Color(red: 0.85, green: 0.47, blue: 0.13), // orange
        Color(red: 0.55, green: 0.35, blue: 0.80), // purple
        Color(red: 0.83, green: 0.25, blue: 0.42), // rose
        Color(red: 0.15, green: 0.55, blue: 0.55), // teal
        Color(red: 0.45, green: 0.42, blue: 0.75), // indigo
        Color(red: 0.55, green: 0.55, blue: 0.20), // olive
        Color(red: 0.60, green: 0.35, blue: 0.25), // sienna
    ]

    static func speakerColor(_ name: String) -> Color {
        if name == "You" { return accent }
        if name == "Others" { return .secondary }
        var hash = 0
        for scalar in name.unicodeScalars {
            hash = (hash &* 31) &+ Int(scalar.value)
        }
        return speakerPalette[abs(hash) % speakerPalette.count]
    }

    static func initials(_ name: String) -> String {
        if name == "You" { return "You" }
        let words = name.split(separator: " ")
        if words.count >= 2, let a = words.first?.first, let b = words.last?.first {
            return String([a, b]).uppercased()
        }
        return String(name.prefix(2)).uppercased()
    }

    static func appSymbol(_ appName: String) -> String {
        let lower = appName.lowercased()
        if lower.contains("zoom") { return "video.fill" }
        if lower.contains("meet") { return "video.badge.waveform.fill" }
        if lower.contains("teams") { return "person.2.fill" }
        if lower.contains("webex") { return "video.fill" }
        if lower.contains("manual") { return "mic.fill" }
        if lower.contains("granola") { return "note.text" }
        if lower.contains("note") { return "doc.text" }
        return "waveform"
    }
}

/// Rounded square with the meeting app's symbol, used in lists and headers.
struct AppBubble: View {
    let appName: String
    var size: CGFloat = 34

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(CedarTheme.accentSoft)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: CedarTheme.appSymbol(appName))
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(CedarTheme.accent)
            )
    }
}

/// Colored circle with initials, used in the transcript.
struct SpeakerAvatar: View {
    let name: String
    var size: CGFloat = 30

    var body: some View {
        Circle()
            .fill(CedarTheme.speakerColor(name))
            .frame(width: size, height: size)
            .overlay(
                Text(CedarTheme.initials(name))
                    .font(.system(size: size * 0.30, weight: .bold))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
            )
    }
}

/// Small status pill, e.g. Recording / Processing.
struct StatusPill: View {
    let text: String
    let color: Color
    var pulsing: Bool = false

    @State private var on = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .opacity(pulsing ? (on ? 1 : 0.25) : 1)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(color.opacity(0.12), in: Capsule())
        .onAppear {
            guard pulsing else { return }
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) {
                on = true
            }
        }
    }
}
