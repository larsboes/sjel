import AppKit
import SjelKit
import SwiftUI

/// What went to the Trash, by the path it had before.
struct StorageTrashOutcome: Sendable {
    var places: [String: URL] = [:]
    var error: String?
}

/// Items that went to the Trash together, with the result before.
struct StorageCleanupMove {
    let items: [StorageCleanupItem]
    let places: [String: URL]
    let before: StorageCleanupResult
    var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
}

/// The clean-up scan, the picked rows and the way back. It outlives the page, so a slow scan goes on when the owner looks at the map.
@MainActor @Observable
final class StorageCleanupModel {
    static let shared = StorageCleanupModel()

    var result: StorageCleanupResult?
    private(set) var picked: Set<String> = []
    /// Set while a scan runs.
    var stage: StorageCleanupStage?
    var isConfirming = false
    /// Set while files move to the Trash or back.
    private(set) var isMoving = false
    var moved: StorageCleanupMove?
    var problem: String?

    private var scan: Task<Void, Never>?
    private let find: @Sendable (@escaping @Sendable (StorageCleanupStage) -> Void) async -> StorageCleanupResult?
    private let programs: @Sendable () -> Set<String>
    private let trash: ([URL]) async -> StorageTrashOutcome

    init(find: @escaping @Sendable (@escaping @Sendable (StorageCleanupStage) -> Void) async -> StorageCleanupResult? = { progress in
             await StorageScanner.cleanup(configuration: SjelPaths.macProject.appending(path: "storage.json"), progress: progress)
         },
         programs: @escaping @Sendable () -> Set<String> = StorageScanner.runningPrograms,
         trash: @escaping ([URL]) async -> StorageTrashOutcome = StorageCleanupModel.recycle) {
        (self.find, self.programs, self.trash) = (find, programs, trash)
    }

    func start() {
        guard stage == nil, !isMoving else { return }
        stage = .looking
        moved = nil
        problem = nil
        picked = []
        scan = Task {
            let found = await find { stage in
                Task { @MainActor in
                    if self.stage != nil { self.stage = stage }
                }
            }
            if let found, !Task.isCancelled { result = found }
            stage = nil
        }
    }

    /// The earlier result stays.
    func stop() { scan?.cancel() }

    func canPick(_ item: StorageCleanupItem) -> Bool { result?.canPick(item, with: picked) == true }

    func toggle(_ item: StorageCleanupItem) {
        if picked.remove(item.id) == nil, canPick(item) { picked.insert(item.id) }
    }

    /// Moves only what still is as the scan saw it. The Trash is the only way out: nothing here deletes a file.
    func moveToTrash(_ items: [StorageCleanupItem]) async {
        guard let before = result, !isMoving, !items.isEmpty else { return }
        isMoving = true
        defer { isMoving = false }
        let (ready, staying) = StorageScanner.readyForTrash(items, programs: programs())
        let outcome = ready.isEmpty ? StorageTrashOutcome() : await trash(ready.map(\.url))
        let gone = ready.filter { outcome.places[$0.id] != nil }
        let ids = Set(gone.map(\.id))
        result = before.without(ids)
        picked.subtract(ids)
        moved = gone.isEmpty ? nil : StorageCleanupMove(items: gone, places: outcome.places, before: before)
        let failed = ready.count - gone.count
        let reasons = staying + (failed > 0 ? ["\(sjelCount(failed, "item")) could not move. \(outcome.error ?? "")"] : [])
        problem = reasons.isEmpty ? nil : reasons.joined(separator: " · ")
    }

    /// Moves the last items back, unless something else is at their old place.
    func undo() {
        guard let last = moved, !isMoving else { return }
        var left: Set<String> = [], error: String?
        for item in last.items {
            guard let place = last.places[item.id] else { continue }
            do { try FileManager.default.moveItem(at: place, to: item.url) } catch let failure {
                left.insert(item.id)
                error = failure.localizedDescription
            }
        }
        result = last.before.without(left)
        moved = nil
        problem = error.map { "\(sjelCount(left.count, "item")) stayed in the Trash. \($0)" }
    }

    func dismiss() { (moved, problem) = (nil, nil) }

    static func recycle(_ urls: [URL]) async -> StorageTrashOutcome {
        await withCheckedContinuation { done in
            NSWorkspace.shared.recycle(urls) { places, error in
                done.resume(returning: .init(places: Dictionary(places.map { ($0.key.path, $0.value) }) { first, _ in first }, error: error?.localizedDescription))
            }
        }
    }
}

/// Storage → Clean Up: three lists to pick from, and the Trash.
extension AppInventoryView {
    private func shownCleanup(_ list: StorageCleanupItem.List) -> [StorageCleanupItem] {
        (storageCleanup.result?.items(list) ?? []).filter { matchesSearch($0.name, $0.what, $0.url.path) }
    }

    /// A row that the search hides does not move.
    private var pickedCleanup: [StorageCleanupItem] {
        StorageCleanupItem.List.allCases.flatMap(shownCleanup).filter { storageCleanup.picked.contains($0.id) }
    }

    var storageCleanupSummary: String {
        guard storageCleanup.stage == nil, let result = storageCleanup.result, result.problem == nil else {
            return "Apps not opened for months, old installers and duplicate files."
        }
        let picked = pickedCleanup
        guard !picked.isEmpty else { return "\(sjelCount(result.items.count, "item")) found · Pick what can go" }
        return "\(picked.count) picked · \(StorageReport.format(picked.reduce(0) { $0 + $1.bytes }))"
    }

    @ViewBuilder
    var storageCleanupControls: some View {
        let model = storageCleanup
        if model.stage != nil {
            Button("Stop", action: model.stop)
        } else if let result = model.result, !result.items.isEmpty {
            Button("Look Again", action: model.start).disabled(model.isMoving)
            Button("Move to Trash…") { model.isConfirming = true }
                .buttonStyle(.glassProminent)
                .disabled(pickedCleanup.isEmpty || model.isMoving)
                .accessibilityIdentifier("sjel.storage.moveToTrash")
        } else {
            Button(model.result == nil ? "Look for Items" : "Look Again", action: model.start).buttonStyle(.glassProminent)
        }
    }

    @ViewBuilder
    var storageCleanupContent: some View {
        let model = storageCleanup
        Group {
            cleanupNotices
            if let stage = model.stage {
                loadingList(Self.text(stage))
            } else if let problem = model.result?.problem {
                emptyList("Cannot Look for Items", "exclamationmark.triangle", problem)
            } else if let result = model.result {
                let lists = StorageCleanupItem.List.allCases.map { ($0, shownCleanup($0)) }.filter { !$0.1.isEmpty }
                if result.items.isEmpty {
                    emptyList("Nothing to Clean Up", "checkmark.circle", "No unused app, old installer or large duplicate.")
                } else if lists.isEmpty {
                    noSearchMatches
                } else {
                    ForEach(lists, id: \.0) { list, items in cleanupList(list, items, at: result.at) }
                }
                cleanupLeftOut(result)
            } else {
                emptyList("Find What Can Go", "sparkles", "Sjel looks slowly, so that the Mac stays cool. You can go on working.")
            }
        }
        .confirmationDialog("Move \(sjelCount(pickedCleanup.count, "item")) to the Trash?",
                            isPresented: Binding { model.isConfirming } set: { model.isConfirming = $0 }) {
            let items = pickedCleanup
            Button("Move to Trash", role: .destructive) { Task { await model.moveToTrash(items) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Self.confirmation(pickedCleanup))
        }
    }

    static func text(_ stage: StorageCleanupStage) -> String {
        switch stage {
        case .looking: "Looking for items…"
        case .comparing(let done, let total): "Comparing file \(done) of \(total)…"
        }
    }

    /// Names every picked item up to a limit, because the list can be out of sight.
    static func confirmation(_ items: [StorageCleanupItem], limit: Int = 8) -> String {
        let names = items.prefix(limit).map(\.name) + (items.count > limit ? ["and \(items.count - limit) more"] : [])
        let size = StorageReport.format(items.reduce(0) { $0 + $1.bytes })
        return names.joined(separator: "\n") + "\n\n\(size) becomes free when you empty the Trash."
    }

    @ViewBuilder
    private var cleanupNotices: some View {
        let model = storageCleanup
        if let moved = model.moved {
            noticeLine("\(sjelCount(moved.items.count, "item")) in the Trash · \(StorageReport.format(moved.bytes)) becomes free when you empty it",
                       systemImage: "trash", tint: .secondary) {
                Button("Undo", action: model.undo).accessibilityIdentifier("sjel.storage.undoTrash")
                Button("Dismiss", action: model.dismiss).buttonStyle(.borderless)
            }
        }
        if let problem = model.problem {
            noticeLine(problem, systemImage: "exclamationmark.triangle", tint: .orange) {
                if model.moved == nil { Button("Dismiss", action: model.dismiss).buttonStyle(.borderless) }
            }
        }
    }

    private func cleanupList(_ list: StorageCleanupItem.List, _ items: [StorageCleanupItem], at now: Date) -> some View {
        let heading = switch list {
        case .apps: "Apps not opened for months"
        case .installers: "Old installers"
        case .duplicates: "Duplicates"
        }
        return rowCard {
            HStack {
                Text(heading)
                Spacer()
                // All copies of a file together are not what can become free.
                if list != .duplicates { Text(StorageReport.format(items.reduce(0) { $0 + $1.bytes })).monospacedDigit() }
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(SjelText.secondary)
            ForEach(items) { item in
                if list == .duplicates, item.id != items.first?.id, startsGroup(item, in: items) { Divider().padding(.vertical, SjelSpacing.xs) }
                cleanupRow(item, at: now)
            }
            if items.contains(where: { $0.url.pathExtension.lowercased() == "zip" && list == .installers }) {
                Text("A zip file can hold your own files. Look inside first.").font(.footnote).foregroundStyle(SjelText.secondary)
            }
        }
    }

    /// The copies of one file stand together, so a group starts where the row above is not a copy.
    private func startsGroup(_ item: StorageCleanupItem, in items: [StorageCleanupItem]) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == item.id }), index > 0 else { return true }
        return !item.copies.contains { $0.url.path == items[index - 1].id }
    }

    private func cleanupRow(_ item: StorageCleanupItem, at now: Date) -> some View {
        let model = storageCleanup, isPicked = model.picked.contains(item.id), canPick = isPicked || model.canPick(item)
        let day = item.lastUsed?.formatted(date: .abbreviated, time: .omitted)
        let facts: [String?] = switch item.list {
        // The heading says that these are apps, and the reason is their last use.
        case .apps: [[item.reason(at: now), day].compactMap { $0 }.joined(separator: ", since ")]
        case .installers: [item.what, item.reason(at: now), day.map { "last opened \($0)" } ?? "last use unknown"]
        case .duplicates: [canPick ? nil : "This copy stays", item.what, "in \(StorageCleanupItem.folder(item.url))", item.reason(at: now), day.map { "last opened \($0)" } ?? "last use unknown"]
        }
        let detail = (facts + [item.isSizeCertain ? nil : "may share its space with another file"]).compactMap { $0 }.joined(separator: " · ")
        // Only the checkbox of the copy that stays is dim. Its text is as important as the others.
        let ink = Color(nsColor: .labelColor)
        return HStack(spacing: SjelSpacing.s) {
            Toggle(isOn: Binding { isPicked } set: { _ in model.toggle(item) }) {
                HStack(spacing: SjelSpacing.s) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).fontWeight(.medium).foregroundStyle(ink).lineLimit(1).truncationMode(.middle)
                        Text(detail.prefix(1).capitalized + detail.dropFirst()).font(.callout).foregroundStyle(SjelText.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: SjelSpacing.s)
                    Text(StorageReport.format(item.bytes)).font(.callout.monospacedDigit().weight(.semibold)).foregroundStyle(ink)
                }
                .contentShape(Rectangle())
                .padding(.leading, SjelSpacing.xs)
            }
            .toggleStyle(.checkbox)
            .disabled(!canPick || model.isMoving)
            .help(item.url.path)
            Button("Show \(item.name) in Finder", systemImage: "magnifyingglass") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show in Finder")
        }
        .padding(.vertical, SjelSpacing.xs)
    }

    @ViewBuilder
    private func cleanupLeftOut(_ result: StorageCleanupResult) -> some View {
        if result.homebrewApps > 0 {
            noticeLine("Homebrew installed \(sjelCount(result.homebrewApps, "more unused app")) and has to remove \(result.homebrewApps == 1 ? "it" : "them")",
                       systemImage: "shippingbox", tint: .secondary) {
                Button("Open Cleanup") { tab = .cleanup }
            }
        }
        if !result.notes.isEmpty {
            Text("Left out: \(result.notes.joined(separator: " · "))").font(.footnote).foregroundStyle(SjelText.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
