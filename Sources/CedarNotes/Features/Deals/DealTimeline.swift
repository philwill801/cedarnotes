import Foundation

struct ProjectDecision: Codable, Identifiable, Equatable {
    let id: UUID
    let meetingID: Int64
    let createdAt: Date
    let text: String
    var reason: String? = nil
    var supersedes: UUID? = nil
}

/// A temporary decision draft belongs to one deal and one source call.
struct ProjectDecisionDrafts {
    struct Scope: Hashable {
        let folderID: String
        let meetingID: Int64
    }
    struct Input {
        var text = ""
        var reason = ""
        var supersedes: UUID? = nil
    }
    private var scopes: [Scope: Input] = [:]
    subscript(_ scope: Scope) -> Input {
        get { scopes[scope] ?? Input() }
        set { scopes[scope] = newValue }
    }
    mutating func clear(_ scope: Scope) { scopes.removeValue(forKey: scope) }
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

    static func confirmedDecision(_ text: String, meetingID: Int64, now: Date = Date(), id: UUID = UUID(),
                                  reason: String = "", supersedes: UUID? = nil, prior: [ProjectDecision] = [],
                                  permittedSourceIDs: Set<Int64>? = nil) -> ProjectDecision? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 800, why.count <= 1200, meetingID > 0,
              permittedSourceIDs?.contains(meetingID) != false else { return nil }
        if let supersedes {
            guard let permittedSourceIDs, supersedes != id,
                  prior.contains(where: { $0.id == supersedes && permittedSourceIDs.contains($0.meetingID) }),
                  !prior.contains(where: { $0.supersedes == supersedes }) else { return nil }
        }
        return ProjectDecision(id: id, meetingID: meetingID, createdAt: now, text: t,
                               reason: why.isEmpty ? nil : why, supersedes: supersedes)
    }

    static func decisionTests() -> [(String, Bool)] {
        let d1 = ProjectDecisionDrafts.Scope(folderID: "a", meetingID: 1)
        let d2 = ProjectDecisionDrafts.Scope(folderID: "b", meetingID: 1)
        let d3 = ProjectDecisionDrafts.Scope(folderID: "a", meetingID: 2)
        var drafts = ProjectDecisionDrafts()
        drafts[d1].text = "original draft"
        drafts[d2].text = "other deal"
        let draftScope = drafts[d1].text == "original draft" && drafts[d2].text == "other deal" && drafts[d3].text.isEmpty
        drafts.clear(d2)
        let oldID = UUID()
        let old = ProjectDecision(id: oldID, meetingID: 1, createdAt: .distantPast, text: "Old direction")
        let replacement = confirmedDecision("New direction", meetingID: 2, reason: " Updated scope ", supersedes: oldID,
                                            prior: [old], permittedSourceIDs: [1,2])
        let denied = confirmedDecision("Other deal direction", meetingID: 2, supersedes: oldID,
                                       prior: [old], permittedSourceIDs: [2])
        let duplicate = confirmedDecision("Third direction", meetingID: 2, supersedes: oldID,
                                          prior: [old] + [replacement].compactMap { $0 }, permittedSourceIDs: [1,2])
        let oldBytes = Data("{\"id\":\"\(oldID.uuidString)\",\"meetingID\":1,\"createdAt\":0,\"text\":\"Old direction\"}".utf8)
        let readsLegacy = (try? JSONDecoder().decode(ProjectDecision.self, from: oldBytes)).map { $0.reason == nil && $0.supersedes == nil } == true
        return [
            ("drafts keep deal and source-call scope when switching", draftScope && drafts[d2].text.isEmpty && drafts[d1].text == "original draft"),
            ("explicit replacement links its prior decision and reason", replacement?.supersedes == oldID && replacement?.reason == "Updated scope" && replacement?.meetingID == 2),
            ("reversal cannot reference a decision outside current deal membership", denied == nil),
            ("a superseded decision does not accept conflicting duplicate reversal", duplicate == nil),
            ("legacy decisions decode without a reason or reverse link", readsLegacy),
        ]
    }

    /// A match is a suggestion to review, never an automatic merge or new obligation.
    static func commitmentKey(text: String, owner: String) -> String {
        let t = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        let o = owner.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.isEmpty || o.isEmpty ? "" : o + "|" + t
    }
}
