import Photos
import SjelKit
import SwiftUI

struct ReviewAlbumPicker: View {
    @Binding var order: ReviewOrder
    let onReview: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var albums: [ReviewAlbum] = []
    @State private var selected: Set<String> = []
    @State private var message: String?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            Text("Review Photos Albums").font(.title2.bold())
            Text("Choose one or more albums. Photos in more than one album only appear once.")
                .foregroundStyle(SjelText.secondary)
            if loading {
                ProgressView()
            } else if let message {
                Text(message).foregroundStyle(SjelText.secondary)
            } else {
                List(albums) { album in
                    Toggle(album.title, isOn: Binding(get: { selected.contains(album.id) }, set: { on in
                        if on { selected.insert(album.id) } else { selected.remove(album.id) }
                    }))
                    .toggleStyle(.checkbox)
                }.frame(minHeight: 230)
            }
            Picker("Order", selection: $order) {
                ForEach(ReviewOrder.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            Text(order == .lowestScore
                 ? "Scores every still once with Apple Vision, then shows the weakest first. Scores stay on this Mac for the next batches. A low score is a hint to look, not a reason to discard."
                 : "Newest capture date first.")
                .font(.callout).foregroundStyle(SjelText.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Review Selected Albums") { onReview(selected.sorted()) }
                    .buttonStyle(.glassProminent).disabled(selected.isEmpty)
            }
        }
        .buttonStyle(.glass)
        .padding(SjelSpacing.l).frame(width: 440)
        .background(SjelSurface.canvas)
        .task {
            let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard !Task.isCancelled else { return }
            if access == .authorized || access == .limited {
                albums = await Task.detached { reviewAlbums() }.value
                if albums.isEmpty { message = "No regular Photos albums are available." }
            } else {
                message = "Allow Photos access in System Settings → Privacy & Security → Photos."
            }
            loading = false
        }
    }
}
