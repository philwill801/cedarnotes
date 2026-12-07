import Foundation
import Carbon.HIToolbox

/// A parsed global hotkey. Modifier bits match Carbon's cmdKey/shiftKey/optionKey/controlKey.
struct HotkeyConfig: Equatable {
    enum Mode: String, CaseIterable, Identifiable {
        case toggle, hold
        var id: String { rawValue }
        var title: String { self == .toggle ? "Press to start, press to stop" : "Hold to talk" }
    }

    static let cmd: UInt32 = 256
    static let shift: UInt32 = 512
    static let option: UInt32 = 2048
    static let control: UInt32 = 4096

    var modifiers: UInt32
    var keyCode: UInt32

    static let defaultSpec = "ctrl+option+space"

    static let keyCodes: [String: UInt32] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
        "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53, "esc": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]

    /// "ctrl+option+space" -> config. Returns nil unless there is exactly one key and at
    /// least one modifier (a bare key would hijack typing).
    static func parse(_ spec: String) -> HotkeyConfig? {
        var mods: UInt32 = 0
        var key: UInt32?
        let parts = spec.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.isEmpty { return nil }
        for p in parts {
            switch p {
            case "cmd", "command": mods |= cmd
            case "shift": mods |= shift
            case "opt", "option", "alt": mods |= option
            case "ctrl", "control": mods |= control
            default:
                guard let code = keyCodes[p], key == nil else { return nil }
                key = code
            }
        }
        guard let k = key, mods != 0 else { return nil }
        return HotkeyConfig(modifiers: mods, keyCode: k)
    }

    var description: String {
        var parts: [String] = []
        if modifiers & HotkeyConfig.control != 0 { parts.append("Control") }
        if modifiers & HotkeyConfig.option != 0 { parts.append("Option") }
        if modifiers & HotkeyConfig.shift != 0 { parts.append("Shift") }
        if modifiers & HotkeyConfig.cmd != 0 { parts.append("Command") }
        let name = HotkeyConfig.keyCodes.first(where: { $0.value == keyCode && $0.key.count > 1 })?.key
            ?? HotkeyConfig.keyCodes.first(where: { $0.value == keyCode })?.key ?? "?"
        parts.append(name.capitalized)
        return parts.joined(separator: " + ")
    }
}

/// Carbon global hotkey registration. Works without Accessibility permission.
final class GlobalHotkey {
    static let shared = GlobalHotkey()
    private var ref: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}

    func register(_ config: HotkeyConfig) {
        unregister()
        if handlerRef == nil {
            var specs = [
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
            ]
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
                guard let event else { return noErr }
                let kind = GetEventKind(event)
                DispatchQueue.main.async {
                    if kind == UInt32(kEventHotKeyPressed) { GlobalHotkey.shared.onPress() }
                    else if kind == UInt32(kEventHotKeyReleased) { GlobalHotkey.shared.onRelease() }
                }
                return noErr
            }, 2, &specs, nil, &handlerRef)
        }
        let id = EventHotKeyID(signature: OSType(0x43444E54), id: 1) // 'CDNT'
        RegisterEventHotKey(config.keyCode, config.modifiers, id, GetApplicationEventTarget(), 0, &ref)
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}
