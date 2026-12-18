import SwiftUI
import AppKit

// Permanent delete of one call: transcript, speakers, entities, summary, notes, audio
// (every part), images, folder membership, saved voiceprints and commitments from it.

enum CallEraser {
    /// Per-call keys in the feature store, stored as "<prefix>.<meetingId>".
    static let kvPrefixes = ["member", "notes", "chosen", "summarybackup", "pending"]

    static func isAudioFile(_ name: String, id: Int64) -> Bool {
        name.hasPrefix("meeting-\(id).") || name.hasPrefix("meeting-\(id)-")
    }

    static func erase(id: Int64) {
        _ = FeatureKV.get("library", "x")          // makes sure the table exists
        Database.shared.deleteMeeting(id: id)      // segments, speakers, entities cascade
        let dir = Database.audioDirectory()
        if let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
            for n in names where isAudioFile(n, id: id) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(n)) }
        }
        for p in kvPrefixes { Database.shared.exec("DELETE FROM feature_kv WHERE k = '\(p).\(id)';") }
        for (key, value) in FeatureKV.list("decisions", prefix: "folder.") {
            if let rows = try? JSONDecoder().decode([ProjectDecision].self, from: Data(value.utf8)), rows.contains(where: { $0.meetingID == id }) {
                FeatureKV.setJSON("decisions", key, rows.filter { $0.meetingID != id })
            }
        }
        ImageAttachments.removeAll(meetingId: id)
        let keep = Commitments.all().filter { $0.meetingId != id }
        if keep.count != Commitments.all().count { Commitments.save(keep) }
    }

    /// Asks first. Returns true if the call was deleted.
    @MainActor @discardableResult
    static func confirmAndErase(_ meeting: Meeting, state: AppState) -> Bool {
        if meeting.status == "recording" || state.workingOnMeeting.contains(meeting.id) {
            let a = NSAlert()
            a.messageText = "This call is still being recorded or processed"
            a.informativeText = "Stop it and let it finish, then delete it."
            a.runModal()
            return false
        }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Delete \"\(meeting.title)\" forever?"
        alert.informativeText = "This permanently removes its transcript, summary, notes, audio and attachments from this Mac. It cannot be undone."
        alert.addButton(withTitle: "Delete forever")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        state.eraseCall(meetingId: meeting.id)
        return true
    }

    static func tests() -> [(String, Bool)] {
        let a = Database.shared.createImportedMeeting(title: "ZZ erase A", appName: "Zoom", startedAt: Date(), endedAt: Date())
        let b = Database.shared.createImportedMeeting(title: "ZZ erase B", appName: "Zoom", startedAt: Date(), endedAt: Date())
        Database.shared.addSegment(meetingId: a, t: 1, channel: "You", text: "alpha words")
        Database.shared.addSegment(meetingId: b, t: 1, channel: "You", text: "beta words")
        let dir = Database.audioDirectory()
        let fm = FileManager.default
        let files = ["meeting-\(a).wav.enc", "meeting-\(a)-part123.wav.enc", "meeting-\(b).wav.enc"].map { dir.appendingPathComponent($0) }
        for f in files { try? Data([1, 2, 3]).write(to: f) }
        for id in [a, b] {
            FeatureKV.set("notes", "notes.\(id)", "my notes \(id)")
            FeatureKV.set("library", "member.\(id)", "[]")
            FeatureKV.set("voice", "pending.\(id)", "{}")
        }
        var cs = Commitments.all()
        let saved = cs
        cs.append(Commitment(id: "\(a)|zz erase task", meetingId: a, meetingTitle: "A", text: "zz erase task", owner: "me", due: nil, created: Date()))
        cs.append(Commitment(id: "\(b)|zz keep task", meetingId: b, meetingTitle: "B", text: "zz keep task", owner: "me", due: nil, created: Date()))
        Commitments.save(cs)
        let kvBefore = FeatureKV.get("notes", "notes.\(a)") == "my notes \(a)"

        erase(id: a)

        let gone = !Database.shared.meetings().contains { $0.id == a } && !Database.shared.trashedMeetings().contains { $0.0.id == a }
        let segGone = Database.shared.segments(meetingId: a).isEmpty
        let audioGone = !fm.fileExists(atPath: files[0].path) && !fm.fileExists(atPath: files[1].path)
        let kvGone = FeatureKV.get("notes", "notes.\(a)") == nil && FeatureKV.get("library", "member.\(a)") == nil && FeatureKV.get("voice", "pending.\(a)") == nil
        let otherKept = Database.shared.meetings().contains { $0.id == b } && Database.shared.segments(meetingId: b).count == 1
            && fm.fileExists(atPath: files[2].path) && FeatureKV.get("notes", "notes.\(b)") == "my notes \(b)"
        let tasks = Commitments.all()
        let tasksOk = !tasks.contains { $0.meetingId == a } && tasks.contains { $0.meetingId == b }
        let nameRule = isAudioFile("meeting-5.wav.enc", id: 5) && isAudioFile("meeting-5-part9.wav", id: 5) && !isAudioFile("meeting-55.wav.enc", id: 5) && !isAudioFile("meeting-15-part1.wav", id: 5)

        erase(id: b)
        Commitments.save(saved)
        return [
            ("Erase: setup wrote the call's notes", kvBefore),
            ("Erase: call and transcript are gone for good (not in Trash either)", gone && segGone),
            ("Erase: every audio file of the call is removed, including resumed parts", audioGone),
            ("Erase: notes, folder membership and voiceprints of the call are removed", kvGone),
            ("Erase: other calls, their audio and notes are untouched", otherKept),
            ("Erase: commitments from that call are removed, others kept", tasksOk),
            ("Erase: audio file match does not catch other ids (5 vs 55, 15)", nameRule),
            ("Erase: second call deleted too, nothing left behind", !Database.shared.meetings().contains { $0.id == b } && !fm.fileExists(atPath: files[2].path)),
        ]
    }
}
