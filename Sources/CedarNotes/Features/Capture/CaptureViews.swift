import SwiftUI
import AppKit

struct CaptureSnapshotGallery: View {
    let meetingId: Int64
    @State private var records: [SnapshotRecord] = []
    @State private var selected: SnapshotRecord?

    var body: some View {
        Group {
            if records.isEmpty {
                EmptyView()
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Shared screens").font(.headline)
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(records) { r in
                                Button { selected = r } label: {
                                    VStack(spacing: 2) {
                                        CaptureThumb(path: r.path, width: 140)
                                        Text(CaptureClock.format(r.t)).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if let s = selected {
                        CaptureThumb(path: s.path, width: 560)
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 10)
            }
        }
        .onAppear { records = CaptureSnapshotStore.list(meetingId: meetingId) }
    }
}

struct CaptureThumb: View {
    let path: String
    let width: CGFloat
    var body: some View {
        if let key = CaptureSnapshotStore.keyProvider(),
           let png = CaptureSnapshotStore.readDecrypted(from: URL(fileURLWithPath: path), key: key),
           let img = NSImage(data: png) {
            Image(nsImage: img).resizable().scaledToFit().frame(width: width).cornerRadius(6)
        } else {
            RoundedRectangle(cornerRadius: 6).fill(Color.gray.opacity(0.2)).frame(width: width, height: width * 0.6)
        }
    }
}

struct CaptureConsentCard: View {
    @State private var selectedId = CaptureConsent.templates[0].id
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Heads Up notice").font(.headline)
            Text("Copy a short message to tell participants the call is being transcribed.")
                .font(.callout).foregroundStyle(.secondary)
            Picker("Template", selection: $selectedId) {
                ForEach(CaptureConsent.templates) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.segmented)
            Text(CaptureConsent.template(id: selectedId).text)
                .font(.callout)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.1)))
            Button(copied ? "Copied" : "Copy to clipboard") {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(CaptureConsent.template(id: selectedId).text, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
            }
        }
    }
}
