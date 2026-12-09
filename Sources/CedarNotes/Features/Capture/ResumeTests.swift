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
