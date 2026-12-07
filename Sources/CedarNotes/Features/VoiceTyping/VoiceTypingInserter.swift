import Foundation
import AppKit
import ApplicationServices

/// Abstraction over the clipboard so save/restore can be tested with a fake.
protocol PasteboardLike: AnyObject {
    /// Every item as [type: data]; empty when the clipboard is empty.
    func snapshot() -> [[String: Data]]
    func setString(_ s: String)
    func restore(_ items: [[String: Data]])
}

final class SystemPasteboard: PasteboardLike {
    private let pb = NSPasteboard.general
    func snapshot() -> [[String: Data]] {
        (pb.pasteboardItems ?? []).map { item in
            var d: [String: Data] = [:]
            for t in item.types { if let data = item.data(forType: t) { d[t.rawValue] = data } }
            return d
        }
    }
    func setString(_ s: String) {
        pb.clearContents()
        pb.setString(s, forType: .string)
    }
    func restore(_ items: [[String: Data]]) {
        pb.clearContents()
        guard !items.isEmpty else { return }
        let objs: [NSPasteboardItem] = items.map { d in
            let item = NSPasteboardItem()
            for (t, data) in d { item.setData(data, forType: NSPasteboard.PasteboardType(t)) }
            return item
        }
        pb.writeObjects(objs)
    }
}

enum VoiceTypingInserter {
    /// Put `text` on the clipboard, trigger paste, then put the old clipboard back.
    /// `paste` sends Cmd+V; `after` schedules the restore (so the target app has
    /// time to read the clipboard). Tests pass synchronous closures.
    static func insert(_ text: String,
                       pasteboard: PasteboardLike,
                       paste: () -> Void,
                       after: (@escaping () -> Void) -> Void) {
        let saved = pasteboard.snapshot()
        pasteboard.setString(text)
        paste()
        after { pasteboard.restore(saved) }
    }

    static var accessibilityTrusted: Bool { AXIsProcessTrusted() }

    static func requestAccessibility() {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    /// Synthesizes Cmd+V in the focused app. Needs Accessibility permission.
    static func sendPaste() {
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    static func insertIntoFocusedApp(_ text: String) {
        insert(text, pasteboard: SystemPasteboard(), paste: { sendPaste() }, after: { work in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        })
    }
}
