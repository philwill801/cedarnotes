import Foundation

@MainActor
final class VoiceTypingSettings: ObservableObject {
    static let shared = VoiceTypingSettings()
    private let d = UserDefaults.standard

    @Published var enabled: Bool { didSet { d.set(enabled, forKey: "cedarnotes.vt.enabled"); VoiceTypingFeature.applySettings() } }
    @Published var hotkeySpec: String { didSet { d.set(hotkeySpec, forKey: "cedarnotes.vt.hotkey"); VoiceTypingFeature.applySettings() } }
    @Published var modeRaw: String { didSet { d.set(modeRaw, forKey: "cedarnotes.vt.mode") } }
    @Published var styleRaw: String { didSet { d.set(styleRaw, forKey: "cedarnotes.vt.style") } }
    @Published var dictionaryText: String { didSet { d.set(dictionaryText, forKey: "cedarnotes.vt.dictionary") } }

    private init() {
        enabled = d.object(forKey: "cedarnotes.vt.enabled") as? Bool ?? false
        hotkeySpec = d.string(forKey: "cedarnotes.vt.hotkey") ?? HotkeyConfig.defaultSpec
        modeRaw = d.string(forKey: "cedarnotes.vt.mode") ?? HotkeyConfig.Mode.toggle.rawValue
        styleRaw = d.string(forKey: "cedarnotes.vt.style") ?? DictationStyle.casual.rawValue
        dictionaryText = d.string(forKey: "cedarnotes.vt.dictionary") ?? ""
    }

    var mode: HotkeyConfig.Mode { HotkeyConfig.Mode(rawValue: modeRaw) ?? .toggle }
    var style: DictationStyle { DictationStyle(rawValue: styleRaw) ?? .casual }
    var hotkey: HotkeyConfig? { HotkeyConfig.parse(hotkeySpec) }
    var dictionary: [VoiceTypingCleanup.Entry] { VoiceTypingCleanup.parseDictionary(dictionaryText) }
}
