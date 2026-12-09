import SwiftUI

struct CaptureSidebarLink: View {
    var body: some View {
        Button { FeatureNav.shared.route = .capture } label: {
            Label("Capture", systemImage: "record.circle")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12).padding(.vertical, 4)
    }
}

struct CaptureRouteView: View {
    @ObservedObject private var controller = CaptureController.shared
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Capture").font(.title2.bold())
                AppMuteSection()
                Toggle("Show floating indicator while recording", isOn: $controller.indicatorEnabled)
                Toggle("Save snapshots of the call window (shared screens)", isOn: $controller.snapshotsEnabled)
                Text("Snapshots are taken every 15 seconds, near-duplicates are skipped, and files are encrypted on this Mac. Takes effect on the next recording.")
                    .font(.callout).foregroundStyle(.secondary)
                if controller.isActive {
                    HStack {
                        Text("Recording \(controller.elapsedText)")
                        Button(controller.isPaused ? "Resume" : "Pause") { controller.togglePause() }
                    }
                }
                Divider()
                CaptureConsentCard()
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct CaptureDetailSection: View {
    let meeting: Meeting
    var body: some View { CaptureSnapshotGallery(meetingId: meeting.id) }
}

enum CaptureFeature {
    @MainActor static func start() {}
    @MainActor static func meetingFinished(id: Int64) {}
}
