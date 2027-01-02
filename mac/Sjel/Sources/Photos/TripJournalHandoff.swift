import ImageIO
import PhotoReviewKit
import SjelKit
import SwiftUI

/// The shortlist doubles as the review step. Only the last button writes to the vault.
struct TripJournalHandoff: View {
    let trip: TripVaultNote
    let vault: URL
    let picks: [TripPhotoDraft.Pick]
    let remove: (String) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var stage: TripPhotoStage?
    @State private var task: Task<Void, Never>?
    @State private var activity: String?
    @State private var error: String?
    @State private var excluded: Set<String> = []
    @State private var confirmedPlaces: Set<String> = []
    @State private var acceptPartial = false
    @State private var finished = false
    @State private var saving = false

    private var selected: [TripPhotoDraft.Pick] { picks.filter { !excluded.contains($0.id) } }
    private var busy: Bool { task != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(finished ? "Journal saved" : stage != nil ? "Preview journal update" : "Trip shortlist")
                    .font(.title.bold())
                Text(trip.title).font(.headline).foregroundStyle(SjelText.secondary)
            }
            Divider()
            if finished, let plan = stage?.plan {
                ContentUnavailableView("\(plan.newEntries.count) added to the journal", systemImage: "checkmark.circle",
                                       description: Text("The trip plan and Photos library were not changed."))
            } else if let stage {
                preview(stage)
            } else {
                shortlist
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout)
                    .foregroundStyle(.orange).textSelection(.enabled)
            }
            Divider()
            footer
        }
        .padding(SjelSpacing.xl)
        .frame(width: 650, height: 560)
        .interactiveDismissDisabled(busy)
        .onDisappear { if !saving { task?.cancel() } }
    }

    private var shortlist: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(selected.count) selected · Shortlist saved on this Mac").font(.headline)
            if selected.isEmpty {
                ContentUnavailableView("No photos selected", systemImage: "photo.on.rectangle",
                                       description: Text("Return to the grid to add photos to this trip."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(selected) { pick in
                            HStack(spacing: 12) {
                                TripThumbnail(source: .photos(pick.id))
                                Text(pick.label).font(.callout)
                                Spacer()
                                Button("Remove", systemImage: "minus.circle") {
                                    do { try remove(pick.id); excluded.insert(pick.id); error = nil }
                                    catch { self.error = error.localizedDescription }
                                }.labelStyle(.iconOnly).accessibilityLabel("Remove photo taken \(pick.label)")
                            }
                        }
                    }.padding(.trailing, SjelSpacing.s)
                }.disabled(busy)
            }
            Text("Preview checks the originals without downloading from iCloud. No vault files are written until you save.")
                .font(.callout).foregroundStyle(SjelText.secondary)
        }.frame(maxHeight: .infinity, alignment: .top)
    }

    private func preview(_ stage: TripPhotoStage) -> some View {
        let plan = stage.plan
        let days = grouped(plan)
        let titles = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0.label) })
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(plan.journalExists ? "Update existing journal" : "Create journal").font(.headline)
                Spacer()
                Text("\(plan.newEntries.count) new  ·  \(plan.alreadyAttached) already attached")
                    .font(.callout.monospacedDigit())
            }
            Text(plan.journalPath).font(.caption.monospaced()).foregroundStyle(SjelText.secondary).textSelection(.enabled)
            if plan.skippedDuplicates > 0 {
                Text("\(plan.skippedDuplicates) identical copies in the shortlist will be skipped.").font(.callout)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !stage.issues.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("\(stage.issues.count) originals not ready", systemImage: "exclamationmark.triangle").font(.headline)
                            Text("Go back to remove a photo from this shortlist, or retry below. Skipping it for this save keeps it shortlisted.")
                                .font(.callout).foregroundStyle(SjelText.secondary)
                            ForEach(stage.issues) { issue in
                                Text("\(titles[issue.id] ?? "Photo") — \(issue.reason)").font(.callout).textSelection(.enabled)
                            }
                            HStack {
                                if stage.issues.contains(where: \.needsDownload) {
                                    Button("Download & Recheck") { prepare(allowDownloads: true) }
                                }
                                Button("Check Again") { prepare(allowDownloads: false) }
                                if !plan.newEntries.isEmpty {
                                    Toggle("Save only the ready photos", isOn: $acceptPartial).toggleStyle(.checkbox)
                                }
                            }
                        }.padding(SjelSpacing.m).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: SjelRadius.inset, style: .continuous))
                    }
                    if stage.placesUnavailable {
                        Text("Your places could not be read. You can still save the photos.")
                            .font(.callout).foregroundStyle(SjelText.secondary)
                    }
                    if days.isEmpty && stage.issues.isEmpty {
                        Label("Already up to date", systemImage: "checkmark.circle").font(.headline)
                    }
                    ForEach(days) { day in
                        Text(day.id).font(.headline)
                        ForEach(day.entries) { entry in
                            HStack(spacing: 12) {
                                if let url = plan.displaySource(for: entry) { TripThumbnail(source: .file(url)) }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.originals[0].originalName).font(.callout).lineLimit(1)
                                    let display = TripPhotoJournalPlan.canEmbed(entry.displayFile) ? "Original preserved" : "Original linked without an inline preview"
                                    Text(entry.location == nil ? display : "\(display) · GPS available")
                                        .font(.callout).foregroundStyle(SjelText.secondary)
                                }
                                Spacer()
                                if let place = stage.places[entry.id] {
                                    Toggle("Link \(place.title)", isOn: Binding(get: { confirmedPlaces.contains(entry.id) }, set: {
                                        if $0 { confirmedPlaces.insert(entry.id) } else { confirmedPlaces.remove(entry.id) }
                                    })).toggleStyle(.checkbox).help("Suggests a saved place nearby. It does not change the trip map or mark a visit.")
                                }
                            }
                        }
                    }
                }.padding(.trailing, SjelSpacing.s).frame(maxWidth: .infinity, alignment: .leading)
            }.disabled(busy)
            Text("Original metadata, including GPS, is copied to the vault. Confirmed Place links go only in this journal.")
                .font(.callout).foregroundStyle(SjelText.secondary)
        }.frame(maxHeight: .infinity, alignment: .top)
    }

    private var footer: some View {
        HStack {
            if busy {
                ProgressView().controlSize(.small)
                Text(activity ?? "Working…").font(.callout)
                Spacer()
                if !saving { Button("Stop") { task?.cancel(); activity = "Stopping after the current original…" } }
            } else if finished || (stage?.issues.isEmpty == true && stage?.plan.newEntries.isEmpty == true) {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                if let plan = stage?.plan, finished || plan.journalExists {
                    Button("Open in Obsidian", systemImage: "arrow.up.right.square") { openJournal(plan) }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                if stage != nil {
                    Button("Back to Shortlist", systemImage: "chevron.left") { stage = nil; error = nil }
                } else {
                    Button("Back to Photos") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                Spacer()
                if let stage {
                    Button("Save to Journal") { save(stage) }.buttonStyle(.borderedProminent)
                        .disabled(stage.plan.newEntries.isEmpty || (!stage.issues.isEmpty && !acceptPartial))
                } else {
                    Button("Check Originals") { prepare(allowDownloads: false) }
                        .buttonStyle(.borderedProminent).disabled(selected.isEmpty)
                }
            }
        }
    }

    private func prepare(allowDownloads: Bool) {
        let ids = selected.map(\.id), note = trip.url
        let vault = vault
        error = nil
        activity = "Checking the shortlist…"
        task = Task {
            defer { task = nil; activity = nil }
            let report: @MainActor @Sendable (Int, Int) -> Void = { done, total in
                guard task?.isCancelled != true else { return }
                activity = done == total ? "Building the journal preview…" : "Checking original \(done + 1) of \(total)…"
            }
            let worker = Task.detached(priority: .userInitiated) {
                try await TripPhotoStage.prepare(ids: ids, tripNote: note, vaultRoot: vault,
                                                 allowDownloads: allowDownloads, report: report)
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                try Task.checkCancellation()
                stage = result
                confirmedPlaces = []
                acceptPartial = false
            } catch is CancellationError {
                // Keep the previous preview and the draft when a recheck is cancelled.
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func save(_ stage: TripPhotoStage) {
        let links = stage.places.filter { confirmedPlaces.contains($0.key) }
        error = nil
        saving = true
        activity = "Saving journal…"
        task = Task {
            defer { task = nil; saving = false; activity = nil }
            do {
                try await Task.detached(priority: .userInitiated) { try stage.plan.save(placeLinks: links) }.value
                finished = true
            } catch {
                self.stage = nil
                self.error = error.localizedDescription
            }
        }
    }

    private func openJournal(_ plan: TripPhotoJournalPlan) {
        var url = URLComponents(string: "obsidian://open")!
        url.queryItems = [URLQueryItem(name: "path", value: plan.noteURL.path)]
        if let destination = url.url, NSWorkspace.shared.open(destination) { return }
        error = "Obsidian could not open the journal. It was saved at \(plan.journalPath)."
    }

    private struct Day: Identifiable {
        let id: String
        var entries: [TripPhotoEntry]
    }

    private func grouped(_ plan: TripPhotoJournalPlan) -> [Day] {
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: plan.timeZone)
        var days: [Day] = []
        for entry in plan.newEntries.sorted(by: { ($0.capturedAt ?? .distantFuture) < ($1.capturedAt ?? .distantFuture) }) {
            let day = entry.capturedAt.map(formatter.string(from:)) ?? "Unknown capture date"
            if days.last?.id == day { days[days.count - 1].entries.append(entry) }
            else { days.append(Day(id: day, entries: [entry])) }
        }
        return days
    }
}

private struct TripThumbnail: View {
    enum Source: Hashable { case photos(String), file(URL) }
    let source: Source
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous).fill(.quaternary)
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            else { Image(systemName: "photo").foregroundStyle(SjelText.secondary) }
        }.frame(width: 65, height: 50).clipShape(.rect(cornerRadius: SjelRadius.inset, style: .continuous)).accessibilityHidden(true)
            .task(id: source) {
                let result = await Task.detached(priority: .utility) {
                    switch source {
                    case .photos(let id): return loadReviewThumbnail(id: id)
                    case .file(let url):
                        guard let file = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                        return CGImageSourceCreateThumbnailAtIndex(file, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceThumbnailMaxPixelSize: 140
                        ] as CFDictionary)
                    }
                }.value
                if !Task.isCancelled { image = result }
            }
    }
}
