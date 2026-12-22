import SwiftUI
import AppKit

// Follow-ups in the user's own voice: greeting word, closing line, sign-off and length,
// plus a to-do list split into "mine" and "waiting on others". Opens a Mail draft only.

struct FollowUpVoice: Equatable {
    var greeting = "Hi"
    var closing = "Let me know if I missed anything."
    var signoff = "Thanks,"
    var brief = false

    static let key = "cedarnotes.followup.voice"
    static func load() -> FollowUpVoice {
        let d = UserDefaults.standard
        var v = FollowUpVoice()
        v.greeting = d.string(forKey: key + ".greeting") ?? v.greeting
        v.closing = d.string(forKey: key + ".closing") ?? v.closing
        v.signoff = d.string(forKey: key + ".signoff") ?? v.signoff
        v.brief = d.bool(forKey: key + ".brief")
        return v
    }
    func save() {
        let d = UserDefaults.standard
        d.set(greeting, forKey: Self.key + ".greeting"); d.set(closing, forKey: Self.key + ".closing")
        d.set(signoff, forKey: Self.key + ".signoff"); d.set(brief, forKey: Self.key + ".brief")
    }
}

enum FollowUpPlus {
    /// Re-voices a draft made by PrepLogic.followUpDraft.
    static func apply(_ voice: FollowUpVoice, to draft: PrepLogic.FollowUp, myName: String) -> PrepLogic.FollowUp {
        var lines = draft.body.components(separatedBy: "\n")
        if let first = lines.first, first.hasPrefix("Hi ") {
            lines[0] = voice.greeting.trimmingCharacters(in: .whitespaces) + " " + first.dropFirst(3)
        } else if lines.first == "Hi all," {
            lines[0] = voice.greeting + " all,"
        }
        if let i = lines.firstIndex(of: "Let me know if I missed anything.") {
            if voice.closing.trimmingCharacters(in: .whitespaces).isEmpty { lines.remove(at: i) } else { lines[i] = voice.closing }
        }
        if voice.brief, let r = lines.firstIndex(of: "Recap") {
            var end = r + 1
            var kept = 0
            while end < lines.count, lines[end].hasPrefix("- ") {
                if kept >= 3 { lines.remove(at: end); continue }
                kept += 1; end += 1
            }
        }
        var body = lines.joined(separator: "\n")
        let oldSign = myName.isEmpty ? "Thanks" : "Thanks,\n\(myName)"
        if body.hasSuffix(oldSign) {
            let so = voice.signoff.trimmingCharacters(in: .whitespaces)
            let newSign = myName.isEmpty ? so : (so.isEmpty ? myName : so + "\n" + myName)
            body = String(body.dropLast(oldSign.count)) + newSign
        }
        return PrepLogic.FollowUp(to: draft.to, subject: draft.subject, body: body)
    }

    struct Todos: Equatable { var mine: [String]; var others: [String] }

    /// Splits action items by their "[owner]" tag. No tag, "me", "I", "you" or my name means mine.
    static func todos(summary: String, myName: String) -> Todos {
        var mine: [String] = [], others: [String] = []
        let me = Set(["me", "i", "you", "myself", myName.lowercased()].filter { !$0.isEmpty })
        let myFirst = myName.split(separator: " ").first.map { $0.lowercased() } ?? ""
        for item in PrepLogic.actionItems(in: summary) {
            if item.hasPrefix("["), let close = item.firstIndex(of: "]") {
                let owner = item[item.index(after: item.startIndex)..<close].trimmingCharacters(in: .whitespaces)
                let task = item[item.index(after: close)...].trimmingCharacters(in: .whitespaces)
                let o = owner.lowercased()
                if me.contains(o) || (!myFirst.isEmpty && o == myFirst) { mine.append(task) } else { others.append("\(owner): \(task)") }
            } else { mine.append(item) }
        }
        return Todos(mine: mine, others: others)
    }

    static func todoText(_ t: Todos, title: String) -> String {
        var out = "To-dos from \(title)\n"
        out += t.mine.isEmpty ? "\nNothing for me.\n" : "\nMine\n" + t.mine.map { "[ ] " + $0 }.joined(separator: "\n") + "\n"
        if !t.others.isEmpty { out += "\nWaiting on others\n" + t.others.map { "- " + $0 }.joined(separator: "\n") + "\n" }
        return out
    }

    static func tests() -> [(String, Bool)] {
        let guests = [PrepPerson(name: "Sam Lee", email: "sam@outside.example")]
        let summary = "SUMMARY\n- We agreed on pricing.\n- Timeline is tight.\n- Third thing.\n- Fourth thing.\n- Fifth thing.\nACTION ITEMS\n- [Alex] send the contract\n- [Sam] share the data room\n- review the deck"
        let fixtureName = "Alex"
        let base = PrepLogic.followUpDraft(meetingTitle: "Acme", date: Date(timeIntervalSince1970: 0), guests: guests, allAttendees: guests, summary: summary, myName: fixtureName)
        let v = FollowUpVoice(greeting: "Hey", closing: "Shout if anything is off.", signoff: "Cheers,", brief: true)
        let out = apply(v, to: base, myName: fixtureName)
        let none = apply(FollowUpVoice(greeting: "Hi", closing: "", signoff: "Thanks,", brief: false), to: base, myName: fixtureName)
        let t = todos(summary: summary, myName: "Alex Reed")
        let txt = todoText(t, title: "Acme")
        return [
            ("FollowUp: greeting, closing and sign-off use my words", out.body.hasPrefix("Hey Sam,") && out.body.contains("Shout if anything is off.") && out.body.hasSuffix("Cheers,\n\(fixtureName)") && !out.body.contains("Let me know if I missed")),
            ("FollowUp: brief keeps three recap bullets", out.body.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.count == 3 + 3),
            ("FollowUp: empty closing removes the line; default voice changes nothing else", !none.body.contains("missed anything") && none.body.hasPrefix("Hi Sam,") && none.body.hasSuffix("Thanks,\n\(fixtureName)")),
            ("FollowUp: to-dos split mine from others by owner tag", t.mine == ["send the contract", "review the deck"] && t.others == ["Sam: share the data room"]),
            ("FollowUp: to-do text lists mine as checkboxes and others as waiting", txt.contains("[ ] send the contract") && txt.contains("Waiting on others") && txt.contains("- Sam: share the data room")),
            ("FollowUp: the draft is a Mail draft link, never a send", PrepLogic.mailtoURL(to: out.to, subject: out.subject, body: out.body)?.scheme == "mailto"),
        ]
    }
}

struct FollowUpVoiceEditor: View {
    @State private var v = FollowUpVoice.load()
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Your follow-up voice").font(.headline)
            TextField("Greeting word (Hi, Hey, Hello)", text: $v.greeting).textFieldStyle(.roundedBorder)
            TextField("Closing line (blank for none)", text: $v.closing).textFieldStyle(.roundedBorder)
            TextField("Sign-off (Thanks, / Best, / Cheers,)", text: $v.signoff).textFieldStyle(.roundedBorder)
            Toggle("Short recap (3 bullets)", isOn: $v.brief)
        }
        .onChange(of: v) { _, nv in nv.save() }
    }
}

struct FollowUpTodoSection: View {
    let meeting: Meeting
    @State private var shown = false
    var body: some View {
        if meeting.status == "done", !meeting.summary.isEmpty {
            let t = FollowUpPlus.todos(summary: meeting.summary, myName: PrepSettings.myName)
            if !t.mine.isEmpty || !t.others.isEmpty {
                DisclosureGroup("To-do list (\(t.mine.count) mine, \(t.others.count) waiting)", isExpanded: $shown) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(FollowUpPlus.todoText(t, title: meeting.title)).font(.callout).textSelection(.enabled)
                        Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(FollowUpPlus.todoText(t, title: meeting.title), forType: .string) }
                            .controlSize(.small)
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 16).padding(.vertical, 6)
            }
        }
    }
}
