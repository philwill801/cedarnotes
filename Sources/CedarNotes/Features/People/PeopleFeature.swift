import SwiftUI

// Area "People" (branch feature/people-insights). Owned by one builder. Edit ONLY files under
// Features/People/ (plus new files you add in that folder). Shared files are wired
// once by the integrator: you never need to touch AppState, Database,
// ContentView, MeetingDetailView or SelfTest.

/// Entry in the sidebar's feature list. Return EmptyView() if the area has none.
struct PeopleSidebarLink: View {
    var body: some View { EmptyView() }
}

/// Full-pane screen shown when FeatureNav.route == .people.
struct PeopleRouteView: View {
    var body: some View { Text("People").foregroundStyle(.secondary) }
}

/// Section shown under the header of an open meeting. Return EmptyView() if none.
struct PeopleDetailSection: View {
    let meeting: Meeting
    var body: some View { EmptyView() }
}

enum PeopleFeature {
    /// Called once at app launch (after the database is open).
    @MainActor static func start() {}
    /// Called when a meeting finishes and its transcript is final.
    @MainActor static func meetingFinished(id: Int64) {}
}

/// Headless checks run by `CedarNotes --features-test` in CI. Return (name, passed).
enum PeopleTests {
    @MainActor static func run() -> [(String, Bool)] { [] }
}
