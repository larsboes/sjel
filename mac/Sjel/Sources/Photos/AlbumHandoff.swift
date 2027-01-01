import PhotoReviewKit
import SjelKit
import SwiftUI

struct AlbumHandoff: View {
    let selection: PhotoReviewSelection
    @State private var isShowing = false
    @State private var message: String?

    var body: some View {
        HStack(spacing: 10) {
            VaultPhotoHandoff(
                focused: selection.focused,
                onMarkDiscard: selection.setMark.map { setMark in
                    { id in setMark(id, .discard) }
                }
            )
            if let message {
                Label(message, systemImage: "checkmark.circle")
                    .font(.callout).foregroundStyle(SjelText.secondary)
            }
            let count = selection.keep.count + selection.hold.count + selection.discard.count
            Button(count > 0 ? "Preview Albums (\(count))…" : "Preview Albums…", systemImage: "rectangle.stack.badge.plus") {
                isShowing = true
            }
            .disabled(selection.isEmpty)
            .tint(count > 0 ? .accentColor : nil)
        }
        .sheet(isPresented: $isShowing) {
            AlbumPreview(selection: selection) { count in
                message = count == 1 ? "Created 1 album" : "Created \(count) albums"
                isShowing = false
            }
        }
    }
}

private struct AlbumPreview: View {
    let selection: PhotoReviewSelection
    let onSuccess: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var keepTitle = ""
    @State private var holdTitle = ""
    @State private var discardTitle = "Review discards — \(Date.now.formatted(.dateTime.year().month(.abbreviated).day()))"
    @State private var includeKeep = true
    @State private var includeHold = true
    @State private var includeDiscard = false
    @State private var saving = false
    @State private var error: String?

    private var plan: Result<AlbumPlan, any Error> {
        Result {
            try AlbumPlan(keep: (keepTitle, includeKeep ? selection.keep.map(\.id) : []),
                          hold: (holdTitle, includeHold ? selection.hold.map(\.id) : []),
                          discard: (discardTitle, includeDiscard ? selection.discard.map(\.id) : []))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Photos albums").font(.title2.bold())
            Text("These selections will be added to new, unshared albums in Photos. They sync to your devices if iCloud Photos is on.")
                .foregroundStyle(SjelText.secondary)
            VStack(alignment: .leading, spacing: 12) {
                choose(ReviewMark.keep.title, shots: selection.keep, include: $includeKeep, title: $keepTitle)
                choose(ReviewMark.hold.title, shots: selection.hold, include: $includeHold, title: $holdTitle)
                choose("Review discards in Photos", shots: selection.discard, include: $includeDiscard, title: $discardTitle)
                if includeDiscard && !selection.discard.isEmpty {
                    Text("This temporary album lets you review the candidates again in Photos. Delete only in Photos, if you decide to.")
                        .font(.callout).foregroundStyle(SjelText.secondary)
                }
            }.disabled(saving)
            Text("No photos are copied, shared, or deleted.")
                .font(.callout).foregroundStyle(SjelText.secondary)
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            Divider()
            HStack {
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.disabled(saving)
                Button("Create Albums") { create() }
                    .buttonStyle(.borderedProminent)
                    .disabled(saving || (try? plan.get()) == nil)
            }
        }
        .padding(22)
        .frame(width: 550, alignment: .leading)
        .interactiveDismissDisabled(saving)
    }

    @ViewBuilder private func choose(_ label: String, shots: [Shot], include: Binding<Bool>, title: Binding<String>) -> some View {
        if !shots.isEmpty {
            Toggle("\(label) · \(shots.count) \(shots.count == 1 ? "item" : "items")", isOn: include).font(.headline)
            if include.wrappedValue { preview(label, shots: shots, title: title) }
        }
    }

    private func preview(_ label: String, shots: [Shot], title: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            TextField("\(label) album name", text: title, prompt: Text("Enter an album name"))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("\(label) album name")
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(shots) { shot in
                        ZStack {
                            RoundedRectangle(cornerRadius: SjelRadius.chip).fill(.quaternary)
                            if let image = shot.preview {
                                Image(decorative: image, scale: 1).resizable().scaledToFit()
                            } else {
                                Image(systemName: "photo").foregroundStyle(SjelText.secondary)
                            }
                        }
                        .frame(width: 58, height: 48)
                        .clipShape(.rect(cornerRadius: SjelRadius.chip))
                        .accessibilityLabel(shot.kind.rawValue)
                    }
                }.padding(.bottom, SjelSpacing.xs)
            }
        }
    }

    private func create() {
        guard !saving, let reviewed = try? plan.get() else { return }
        saving = true
        error = nil
        Task {
            do {
                try await PhotoAlbumWriter.create(reviewed)
                onSuccess(reviewed.albums.count)
            } catch {
                self.error = error.localizedDescription
                saving = false
            }
        }
    }
}
