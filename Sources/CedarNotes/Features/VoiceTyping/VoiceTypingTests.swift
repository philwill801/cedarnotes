import Foundation

private final class FakePasteboard: PasteboardLike {
    var items: [[String: Data]]
    var log: [String] = []
    init(_ items: [[String: Data]]) { self.items = items }
    func snapshot() -> [[String: Data]] { log.append("snapshot"); return items }
    func setString(_ s: String) { log.append("set"); items = [["public.utf8-plain-text": Data(s.utf8)]] }
    func restore(_ i: [[String: Data]]) { log.append("restore"); items = i }
}

enum VoiceTypingTests {
    @MainActor static func run() -> [(String, Bool)] {
        var out: [(String, Bool)] = []
        func check(_ name: String, _ ok: Bool) { out.append((name, ok)) }
        typealias C = VoiceTypingCleanup

        // Fillers
        check("fillers removed", C.removeFillers("um so I think uh we should go") == "so I think we should go")
        check("filler inside word kept", C.removeFillers("the umbrella is here") == "the umbrella is here")
        check("you know removed with comma", C.removeFillers("it works, you know, fine") == "it works, fine")

        // Casual
        check("casual capitalizes and fixes I", C.clean("i think i can do it today", style: .casual) == "I think I can do it today.")
        check("casual short phrase has no forced period", C.clean("sounds good", style: .casual) == "Sounds good")
        check("casual spoken punctuation", C.clean("hello comma world", style: .casual) == "Hello, world")
        check("casual question mark", C.clean("are you coming question mark", style: .casual) == "Are you coming?")

        // Formal
        let formal = C.clean("i can't make it and it's late", style: .formal)
        check("formal expands contractions", formal == "I cannot make it and it is late.")
        check("formal ends with period", C.clean("thanks for your help", style: .formal) == "Thanks for your help.")

        // Bullets
        let bullets = C.clean("buy milk. call the bank. send the report", style: .bullets)
        check("bullets one per sentence", bullets == "- Buy milk\n- Call the bank\n- Send the report")
        check("empty input gives empty output", C.clean("   ", style: .casual) == "")
        check("only fillers gives empty", C.clean("um uh", style: .casual) == "")

        // Dictionary
        let entries = C.parseDictionary("# names\ncedar notes => CedarNotes\nteh=the\n\nbad line")
        check("dictionary parses two entries", entries.count == 2 && entries[0].to == "CedarNotes" && entries[1].from == "teh")
        check("dictionary replaces whole words only", C.applyDictionary("teh tehran", entries: entries) == "the tehran")
        check("dictionary is case-insensitive", C.applyDictionary("Cedar Notes rocks", entries: entries) == "CedarNotes rocks")
        check("dictionary applied in clean", C.clean("open cedar notes now", style: .casual, dictionary: entries) == "Open CedarNotes now")

        // Hotkey parsing
        let hk = HotkeyConfig.parse("ctrl+option+space")
        check("hotkey default parses", hk == HotkeyConfig(modifiers: HotkeyConfig.control | HotkeyConfig.option, keyCode: 49))
        check("hotkey case and aliases", HotkeyConfig.parse("Cmd + Shift + D") == HotkeyConfig(modifiers: HotkeyConfig.cmd | HotkeyConfig.shift, keyCode: 2))
        check("hotkey needs a modifier", HotkeyConfig.parse("space") == nil)
        check("hotkey needs a key", HotkeyConfig.parse("ctrl+option") == nil)
        check("hotkey rejects two keys", HotkeyConfig.parse("ctrl+a+b") == nil)
        check("hotkey rejects unknown key", HotkeyConfig.parse("ctrl+banana") == nil)
        check("hotkey default spec valid", HotkeyConfig.parse(HotkeyConfig.defaultSpec) != nil)
        check("hotkey description", hk?.description == "Control + Option + Space")

        // Clipboard save/restore
        let original: [[String: Data]] = [["public.utf8-plain-text": Data("my clipboard".utf8)], ["public.png": Data([1, 2, 3])]]
        let fake = FakePasteboard(original)
        var pasted = ""
        VoiceTypingInserter.insert("dictated text", pasteboard: fake, paste: {
            if let d = fake.items.first?["public.utf8-plain-text"] { pasted = String(data: d, encoding: .utf8) ?? "" }
        }, after: { work in work() })
        check("paste sees dictated text", pasted == "dictated text")
        check("clipboard restored after paste", fake.items == original)
        check("clipboard order snapshot-set-restore", fake.log == ["snapshot", "set", "restore"])

        let empty = FakePasteboard([])
        VoiceTypingInserter.insert("x", pasteboard: empty, paste: {}, after: { $0() })
        check("empty clipboard restored to empty", empty.items.isEmpty)

        var deferred: (() -> Void)?
        let late = FakePasteboard(original)
        VoiceTypingInserter.insert("y", pasteboard: late, paste: {}, after: { deferred = $0 })
        check("restore waits for the scheduler", late.items != original)
        deferred?()
        check("restore runs when scheduled", late.items == original)
        return out
    }
}
