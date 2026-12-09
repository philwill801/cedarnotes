import Foundation

enum ResumeTests {
    @MainActor static func run() -> [(String, Bool)] {
        let id = Database.shared.createMeeting(appName: "Test", title: "Resume test")
        Database.shared.setEnded(id: id, at: Date())
        let done = Database.shared.meetings().first { $0.id == id }
        Database.shared.reopenMeeting(id: id)
        let open = Database.shared.meetings().first { $0.id == id }
        Database.shared.endMeeting(id: id)
        let closed = Database.shared.meetings().first { $0.id == id }
        Database.shared.deleteMeeting(id: id)
        return [
            ("Resume: a finished call is 'done' with an end time", done?.status == "done" && done?.endedAt != nil),
            ("Resume: reopening puts it back to recording with no end time", open?.status == "recording" && open?.endedAt == nil),
            ("Resume: ending again closes it", closed?.status == "done" && closed?.endedAt != nil),
        ]
    }
}

extension Meeting {
    /// Whole minutes between start and end, when it has ended.
    var durationMinutesForSplit: Int? {
        guard let e = endedAt else { return nil }
        return Int(e.timeIntervalSince(startedAt) / 60)
    }
}

enum SplitChoices {
    /// Split points offered in the menu: every 5 minutes inside the call, at most 12, evenly thinned.
    static func minutes(total: Int) -> [Int] {
        let all = stride(from: 5, to: max(5, total), by: 5).map { $0 }
        guard all.count > 12 else { return all }
        let step = Double(all.count) / 12.0
        return (0..<12).map { all[Int(Double($0) * step)] }
    }
}

enum SplitTests {
    @MainActor static func run() -> [(String, Bool)] {
        let t0 = Date(timeIntervalSince1970: 5_000_000)
        let id = Database.shared.createMeeting(appName: "Test", title: "Split test")
        Database.shared.exec("UPDATE meetings SET started_at = \(t0.timeIntervalSince1970), ended_at = \(t0.addingTimeInterval(3600).timeIntervalSince1970), status = 'done' WHERE id = \(id);")
        Database.shared.addSegment(meetingId: id, t: 60, channel: "You", text: "first call talk")
        Database.shared.addSegment(meetingId: id, t: 1900, channel: "Others", text: "second call talk")
        let newId = Database.shared.splitMeeting(id: id, at: 1800)
        let a = Database.shared.segments(meetingId: id)
        let b = newId.map { Database.shared.segments(meetingId: $0) } ?? []
        let m2 = Database.shared.meetings().first { $0.id == newId }
        let m1 = Database.shared.meetings().first { $0.id == id }
        let bad = Database.shared.splitMeeting(id: id, at: 99999)
        Database.shared.deleteMeeting(id: id)
        if let n = newId { Database.shared.deleteMeeting(id: n) }
        return [
            ("Split: first call keeps the earlier talk, second gets the later talk", a.map { $0.text } == ["first call talk"] && b.map { $0.text } == ["second call talk"]),
            ("Split: second call's times restart at zero", b.first.map { abs($0.t - 100) < 0.5 } ?? false),
            ("Split: both calls end where expected", m1.flatMap { $0.endedAt }.map { abs($0.timeIntervalSince(t0) - 1800) < 1 } == true && m2.map { abs($0.startedAt.timeIntervalSince(t0) - 1800) < 1 } == true),
            ("Split: a point past the end is refused", bad == nil),
            ("Split: menu offers 5-minute steps, thinned to 12", SplitChoices.minutes(total: 30) == [5, 10, 15, 20, 25] && SplitChoices.minutes(total: 600).count == 12),
        ]
    }
}
