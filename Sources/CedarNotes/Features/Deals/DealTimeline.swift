import Foundation

struct ProjectDecision: Codable, Identifiable, Equatable {
    let id: UUID
    let meetingID: Int64
    let createdAt: Date
    let text: String
}

enum DealTimeline {
    struct Call: Identifiable, Equatable {
        let id: Int64
        let title: String
        let date: Date
        let summary: String
    }

    static func calls(_ meetings: [Meeting], members: Set<Int64>) -> [Call] {
        meetings.filter { members.contains($0.id) && $0.status == "done" }
            .sorted { ($0.startedAt, $0.id) > ($1.startedAt, $1.id) }
            .map { Call(id: $0.id, title: $0.title, date: $0.startedAt, summary: $0.summary) }
    }

    static func confirmedDecision(_ text: String, meetingID: Int64, now: Date = Date(), id: UUID = UUID()) -> ProjectDecision? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 800, meetingID > 0 else { return nil }
        return ProjectDecision(id: id, meetingID: meetingID, createdAt: now, text: t)
    }

    /// A match is a suggestion to review, never an automatic merge or new obligation.
    static func commitmentKey(text: String, owner: String) -> String {
        let t = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        let o = owner.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.isEmpty || o.isEmpty ? "" : o + "|" + t
    }
}
