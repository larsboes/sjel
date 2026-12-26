import Photos
import SjelKit
import SwiftUI

struct ReviewDecisionButtons: View {
    let shot: Shot
    let mark: ReviewMark?
    let reviewLater: ReviewLaterQueue?
    let update: (ReviewMark?) -> Void
    let deferShot: (Shot) -> Void

    var body: some View {
        if let reviewLater, reviewLater.contains(shot.id) {
            Label("Kept for now", systemImage: "clock.badge.checkmark")
                .font(.callout.weight(.medium))
                .help("Change its date or remove it from the Review Later queue.")
        } else {
            VStack(alignment: .leading, spacing: 5) {
                MarkButtons(mark: mark, update: update)
                if let reviewLater {
                    Button("Keep for now", systemImage: "clock") { deferShot(shot) }
                        .buttonStyle(.glass).controlSize(.small)
                        .disabled(!reviewLater.isReady)
                        .help("Set aside in Review Later. Add a date there if useful. Does not change Photos.")
                }
            }
        }
    }
}

struct ReviewLaterView: View {
    let queue: ReviewLaterQueue
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: String?
    @State private var today = ReviewDay(.now)

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            HStack {
                Text("Review Later").font(.title2.bold())
                Spacer()
                if !queue.isReady { Button("Reload Queue") { queue.reload() } }
                Button("Undo Queue Change", systemImage: "arrow.uturn.backward") { queue.undo.undo() }
                    .disabled(!queue.isReady || !queue.undo.canUndo)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Temporary keeps from any batch. A date brings an item to the top of this queue; it never changes or deletes a photo.")
                .foregroundStyle(SjelText.secondary)
            if let message = queue.message {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.primary)
            }
            if !queue.isReady {
                ContentUnavailableView("Queue unavailable", systemImage: "exclamationmark.triangle")
            } else if queue.items.isEmpty {
                ContentUnavailableView("Nothing set aside", systemImage: "clock", description: Text("Use Keep for now on a photo or clip to add it here."))
            } else {
                HSplitView {
                    itemList.frame(minWidth: 225, idealWidth: 245)
                    if let selectedID, let item = queue.items[selectedID] {
                        ReviewLaterDetail(item: item, queue: queue).id(item.id)
                            .padding(.leading, 12).frame(minWidth: 400)
                    } else {
                        ContentUnavailableView("Select an item", systemImage: "photo.on.rectangle")
                            .frame(minWidth: 400)
                    }
                }
            }
        }
        .buttonStyle(.glass)
        .padding(SjelSpacing.l)
        .background(SjelSurface.canvas)
        .frame(minWidth: 720, idealWidth: 840, minHeight: 485, idealHeight: 600)
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            today = ReviewDay(.now)
        }
    }

    private var itemList: some View {
        List(selection: $selectedID) {
            ForEach(ReviewLaterItem.Timing.allCases, id: \.self) { timing in
                let items = queue.orderedItems(for: timing, today: today)
                if !items.isEmpty {
                    Section(timing.rawValue) {
                        ForEach(items) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.kind).font(.callout.weight(.medium))
                                Text(item.capturedAt?.formatted(.dateTime.year().month().day().hour().minute().second()) ?? "Unknown capture date")
                                    .font(.caption).foregroundStyle(SjelText.secondary)
                                if let date = item.reviewOn?.date() {
                                    Label(date.formatted(date: .abbreviated, time: .omitted), systemImage: "calendar")
                                        .font(.caption)
                                }
                            }
                            .padding(.vertical, SjelSpacing.xs)
                            .tag(item.id)
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
    }
}

private struct ReviewLaterDetail: View {
    let item: ReviewLaterItem
    let queue: ReviewLaterQueue
    @State private var proposedDate: Date
    @State private var shot: Shot?
    @State private var loading = true
    @State private var previews = ComparisonPreviews()
    @State private var previewMessage: String?

    init(item: ReviewLaterItem, queue: ReviewLaterQueue) {
        self.item = item
        self.queue = queue
        _proposedDate = State(initialValue: item.reviewOn?.date() ?? .now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            if let shot {
                LargePreview(shot: shot, previews: previews, allowDownload: false, zoom: .constant(ComparisonZoom()))
                    .onAppear { previews.show(PreviewWindow(visible: [shot.id]), allowDownload: false) }
                    .onDisappear { previews.stop() }
            } else if loading {
                ProgressView("Loading local preview…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("No preview", systemImage: "photo", description: Text(previewMessage ?? "This item is no longer available to Sjel. It stays in the queue until you remove it."))
            }
            HStack {
                DatePicker("Review on", selection: $proposedDate, displayedComponents: .date)
                Button("Set Date") { queue.schedule(ReviewDay(proposedDate), id: item.id) }
                    .disabled(ReviewDay(proposedDate) == item.reviewOn)
                if item.reviewOn != nil {
                    Button("Clear Date") { queue.schedule(nil, id: item.id) }
                }
            }
            Divider()
            HStack {
                Text("Only removes this entry. Photos and any batch mark stay as they were.")
                    .font(.caption).foregroundStyle(SjelText.secondary)
                Spacer()
                Button("Remove from Queue") { queue.remove(item.id) }
            }
        }
        .onChange(of: item.reviewOn) { _, updated in proposedDate = updated?.date() ?? .now }
        .task {
            defer { loading = false }
            let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard access == .authorized || access == .limited else {
                previewMessage = "Grant Photos access in Sjel to inspect this item. You can still change its review date."
                return
            }
            let itemID = item.id
            let work = Task.detached { loadQuickShot(id: itemID) }
            let result = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
            if !Task.isCancelled { shot = result }
        }
    }
}
