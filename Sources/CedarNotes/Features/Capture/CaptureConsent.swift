import Foundation

/// Copyable "Heads Up" notices to tell call participants they are being
/// transcribed. Plain text only.
struct ConsentTemplate: Identifiable, Equatable {
    let id: String
    let name: String
    let text: String
}

enum CaptureConsent {
    static let templates: [ConsentTemplate] = [
        ConsentTemplate(
            id: "short",
            name: "Short",
            text: "Heads up: I'm taking notes with a transcription tool on my computer. Nothing is sent to a cloud service. Tell me if you'd rather I didn't."),
        ConsentTemplate(
            id: "formal",
            name: "Formal",
            text: "Notice: this call is being transcribed on my device so I can produce meeting notes. The audio and transcript are stored encrypted on my computer and are not shared with third parties. If you object to this, please say so now and I will stop."),
        ConsentTemplate(
            id: "chat",
            name: "Chat message",
            text: "Quick note: I'm recording and transcribing this call for my own notes (it all stays on my Mac). Happy to pause it anytime if you'd prefer."),
        ConsentTemplate(
            id: "email",
            name: "Calendar invite line",
            text: "I will transcribe this meeting on my own device to take notes. Reply if you prefer that I do not."),
    ]

    static func template(id: String) -> ConsentTemplate {
        templates.first { $0.id == id } ?? templates[0]
    }

    /// Fills `{name}` with the user's name when the template has it; with no
    /// name the placeholder is dropped. Current templates have no placeholder,
    /// so the text passes through unchanged.
    static func render(_ t: ConsentTemplate, yourName: String?) -> String {
        let name = (yourName ?? "").trimmingCharacters(in: .whitespaces)
        var s = t.text.replacingOccurrences(of: "{name}", with: name)
        if !name.isEmpty { s += " - \(name)" }
        return s
    }
}
