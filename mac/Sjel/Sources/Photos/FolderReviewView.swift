import AppKit
import PhotoReviewKit
import SjelKit
import SwiftUI
import UniformTypeIdentifiers

struct FolderReviewView: View {
    private enum ViewMode: String, CaseIterable, Identifiable {
        case pairs = "Single-Level Pairs"
        case index = "Indexed Tree"
        case events = "Event Clusters"
        var id: Self { self }
    }

    private enum ClusterGapPreset: String, CaseIterable, Identifiable {
        case twoHours = "2h · same day"
        case fourHours = "4h · same day"
        case eightHours = "8h · same day"
        case multiDayTrip = "36h · multi-day trip"

        var id: Self { self }

        var maxGapSeconds: TimeInterval {
            switch self {
            case .twoHours: 2 * 3600
            case .fourHours: 4 * 3600
            case .eightHours: 8 * 3600
            case .multiDayTrip: 36 * 3600
            }
        }

        var splitAcrossDays: Bool {
            self != .multiDayTrip
        }
    }

    private struct Selection: Equatable {
        let url: URL
        var start: FolderReview.Cursor?
        var useSaved = true
        private let run = UUID()
    }

    private struct ImportSheetRequest: Identifiable {
        let id = UUID()
        let entries: [IndexedMediaEntry]
        let defaultAlbumTitle: String
    }

    @FocusState private var pairsFocused: Bool
    @State private var picking = false
    @State private var mode: ViewMode = .pairs
    @State private var scan: Selection?
    @State private var report: FolderReview.Report?
    @State private var selected: FolderReview.Pair.ID?
    @State private var error: String?
    @State private var rotations: [URL: Int] = [:]
    @State private var progress = FolderReview.Progress()
    @State private var showReviewed = false
    @State private var showBatchFiles = false
    @State private var isDropTargeted = false

    // Track B: recursive persistent index, cross-folder duplicates, event clusters, and opt-in Photos import.
    @State private var indexResult: FolderMediaIndexResult?
    @State private var indexing = false
    @State private var indexProgressText: String?
    @State private var indexError: String?
    @State private var indexNonce = 0
    @State private var crossFolderOnly = false
    @State private var includeStillsInClusters = false
    @State private var clusterPreset: ClusterGapPreset = .fourHours
    @State private var selectedImportPaths: Set<String> = []
    @State private var importRequest: ImportSheetRequest?
    @State private var importStatusMessage: String?

    private let store = FolderReviewStore(directory: SjelPaths.photoReviewState.appending(path: "Folders"))

    private var visiblePairs: [FolderReview.Pair] {
        (report?.pairs ?? []).filter { showReviewed || !progress.reviewed.contains($0.reviewKey) }
    }

    private var duplicateGroups: [CrossFolderMatchGroup] {
        indexResult?.index.findDuplicateGroups(crossFolderOnly: crossFolderOnly) ?? []
    }

    private var eventClusters: [MediaEventCluster] {
        guard let entries = indexResult?.index.sortedEntries else { return [] }
        let options = MediaEventClusteringOptions(
            includeStills: includeStillsInClusters,
            maxTimeGapSeconds: clusterPreset.maxGapSeconds,
            splitAcrossCalendarDays: clusterPreset.splitAcrossDays,
            maxLocationGapMeters: clusterPreset == .multiDayTrip ? nil : 5_000
        )
        return clusterMediaEvents(entries, options: options)
    }

    private var selectedImportEntries: [IndexedMediaEntry] {
        guard let entries = indexResult?.index.entries else { return [] }
        return selectedImportPaths.compactMap { entries[$0] }.sorted { $0.path < $1.path }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: SjelSpacing.m) {
                VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                    Text("Review Folder").font(.title.bold())
                    Text(scan?.url.path ?? "Compare loose photos and videos, index subfolders, or cluster clips without changing originals.")
                        .foregroundStyle(SjelText.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if scan != nil {
                    Picker("Folder mode", selection: $mode) {
                        ForEach(ViewMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 340)
                }
                if scan != nil, report == nil, error == nil, mode == .pairs {
                    Button("Cancel") { scan = nil }
                }
                if scan == nil {
                    Button("Choose Folder…", systemImage: "folder") { picking = true }
                        .buttonStyle(.glassProminent)
                } else {
                    Button("Change Folder…", systemImage: "folder") { picking = true }
                }
            }.padding(SjelSpacing.l)
            Divider()
            if scan == nil {
                ContentUnavailableView(
                    "Choose or Drop a Folder",
                    systemImage: "folder",
                    description: Text("Drop a folder here or click Choose Folder. Review single-level pairs, index recursive trees for cross-folder duplicates, cluster video events, or opt in to copy selected clips to Apple Photos.")
                )
            } else {
                switch mode {
                case .pairs:
                    pairsBody
                case .index:
                    indexedTreeBody
                case .events:
                    eventClustersBody
                }
            }
        }
        .buttonStyle(.glass)
        .background(SjelSurface.canvas)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
                    .padding(SjelSpacing.m)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return false }
            begin(Selection(url: url))
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .focusable()
        .focusEffectDisabled()
        .focused($pairsFocused)
        .onAppear { pairsFocused = true }
        .onKeyPress("k") {
            guard mode == .pairs, let pair = visiblePairs.first(where: { $0.id == selected }) else { return .ignored }
            toggleReview(pair)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard mode == .pairs else { return .ignored }
            stepPair(1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard mode == .pairs else { return .ignored }
            stepPair(-1)
            return .handled
        }
        .onKeyPress("j") {
            guard mode == .pairs else { return .ignored }
            stepPair(1)
            return .handled
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                begin(Selection(url: url))
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .sheet(item: $importRequest) { request in
            PhotoImportConfirmationSheet(
                entries: request.entries,
                defaultAlbumTitle: request.defaultAlbumTitle
            ) { message in
                importStatusMessage = message
                importRequest = nil
            }
        }
        .task(id: scan) {
            guard let scan else { return }
            let worker = Task.detached(priority: .userInitiated) {
                let access = scan.url.startAccessingSecurityScopedResource()
                defer { if access { scan.url.stopAccessingSecurityScopedResource() } }
                let saved = try store.load(for: scan.url)
                return (try await FolderReview.scan(scan.url, resume: scan.useSaved ? saved.cursor : scan.start), saved)
            }
            do {
                let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, self.scan == scan else { return }
                report = result.0
                var saved = result.1
                saved.cursor = result.0.cursor
                progress = result.1
                persist(saved)
                selected = visiblePairs.first?.id
            } catch {
                guard !Task.isCancelled, self.scan == scan else { return }
                self.error = error.localizedDescription
            }
        }
        .task(id: IndexTrigger(url: scan?.url, active: mode != .pairs, nonce: indexNonce)) {
            guard mode != .pairs, let folderURL = scan?.url else { return }
            if indexResult != nil && indexNonce == 0 { return }
            await runRecursiveIndex(for: folderURL)
        }
    }

    private struct IndexTrigger: Equatable {
        let url: URL?
        let active: Bool
        let nonce: Int
    }

    @ViewBuilder
    private var pairsBody: some View {
        if let report {
            batchBar(report)
            if visiblePairs.isEmpty {
                ContentUnavailableView(
                    report.pairs.isEmpty ? "No candidate pairs in this batch" : "All pairs in this batch reviewed",
                    systemImage: "photo.stack",
                    description: Text(summary(report))
                )
            } else {
                HSplitView {
                    VStack(alignment: .leading, spacing: SjelSpacing.s) {
                        List(visiblePairs, selection: $selected) { pair in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: SjelSpacing.s) {
                                    Text(pair.evidence.rawValue).font(.callout.weight(.semibold))
                                    if progress.reviewed.contains(pair.reviewKey) {
                                        Text("✓ Reviewed")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.green.opacity(0.14), in: Capsule())
                                            .foregroundStyle(.primary)
                                    }
                                }
                                Text(pair.first.url.lastPathComponent).font(.callout).foregroundStyle(SjelText.secondary).lineLimit(1)
                                Text(pair.second.url.lastPathComponent).font(.callout).foregroundStyle(SjelText.secondary).lineLimit(1)
                            }.tag(pair.id)
                        }
                    }.frame(minWidth: 190, idealWidth: 230)
                    if let pair = visiblePairs.first(where: { $0.id == selected }) {
                        comparison(pair)
                    } else {
                        ContentUnavailableView("Select a pair", systemImage: "rectangle.split.2x1")
                    }
                }
                ReviewShortcutLegend(items: [
                    ReviewShortcutItem(key: "↑↓ / J", label: "Next pair"),
                    ReviewShortcutItem(key: "K", label: "Mark reviewed & keep both"),
                    ReviewShortcutItem(key: "Z", label: "Detail zoom"),
                ])
                .padding(.horizontal, SjelSpacing.l)
                .padding(.vertical, SjelSpacing.s)
            }
        } else if let error {
            ContentUnavailableView("Cannot review folder", systemImage: "exclamationmark.triangle", description: Text(error))
        } else {
            ProgressView("Comparing local media…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var indexedTreeBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            indexToolbar
            Divider()
            if indexing {
                ProgressView(indexProgressText ?? "Indexing subfolders and caching metadata…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let indexError {
                ContentUnavailableView("Cannot index folder tree", systemImage: "exclamationmark.triangle", description: Text(indexError))
            } else if let indexResult {
                let groups = duplicateGroups
                if groups.isEmpty {
                    ContentUnavailableView(
                        crossFolderOnly ? "No cross-folder matches" : "No duplicate or similar matches",
                        systemImage: "checkmark.seal",
                        description: Text("Indexed \(indexResult.index.entries.count) local media files across subfolders.")
                    )
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: SjelSpacing.m) {
                            ForEach(groups) { group in
                                GroupBox {
                                    VStack(alignment: .leading, spacing: SjelSpacing.s) {
                                        HStack {
                                            Text(group.kind.rawValue).font(.headline)
                                            if group.spansMultipleFolders {
                                                Text("Cross-folder")
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                                                    .foregroundStyle(.primary)
                                            }
                                            Spacer()
                                            Text("\(group.entries.count) files")
                                                .font(.callout)
                                                .foregroundStyle(SjelText.secondary)
                                        }
                                        ForEach(group.entries) { entry in
                                            indexedEntryRow(entry)
                                        }
                                    }
                                    .padding(SjelSpacing.xs)
                                }
                            }
                        }
                        .padding(SjelSpacing.l)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var eventClustersBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            indexToolbar
            Divider()
            HStack(spacing: SjelSpacing.m) {
                Picker("Grouping", selection: $clusterPreset) {
                    ForEach(ClusterGapPreset.allCases) { Text($0.rawValue).tag($0) }
                }
                .fixedSize()
                Toggle("Include photos", isOn: $includeStillsInClusters)
                    .toggleStyle(.checkbox)
                Spacer()
                Text("\(eventClusters.count) \(eventClusters.count == 1 ? "cluster" : "clusters")")
                    .font(.callout)
                    .foregroundStyle(SjelText.secondary)
            }
            .padding(.horizontal, SjelSpacing.l)
            .padding(.vertical, SjelSpacing.s)
            Divider()

            if indexing {
                ProgressView(indexProgressText ?? "Indexing subfolders for event clustering…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let indexError {
                ContentUnavailableView("Cannot cluster events", systemImage: "exclamationmark.triangle", description: Text(indexError))
            } else if eventClusters.isEmpty {
                ContentUnavailableView(
                    includeStillsInClusters ? "No media files found" : "No video clips found",
                    systemImage: "film.stack",
                    description: Text(includeStillsInClusters
                                      ? "No eligible media files were found in this folder tree."
                                      : "Enable “Include photos” to cluster stills as well.")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: SjelSpacing.m) {
                        ForEach(eventClusters) { cluster in
                            GroupBox {
                                VStack(alignment: .leading, spacing: SjelSpacing.s) {
                                    HStack(alignment: .center, spacing: SjelSpacing.m) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(clusterTitle(cluster)).font(.headline)
                                            Text(clusterSubtitle(cluster))
                                                .font(.callout)
                                                .foregroundStyle(SjelText.secondary)
                                        }
                                        Spacer()
                                        let allSelected = cluster.entries.allSatisfy { selectedImportPaths.contains($0.path) }
                                        Button(allSelected ? "Deselect Cluster" : "Select Cluster") {
                                            if allSelected {
                                                for entry in cluster.entries { selectedImportPaths.remove(entry.path) }
                                            } else {
                                                for entry in cluster.entries { selectedImportPaths.insert(entry.path) }
                                            }
                                        }
                                        .controlSize(.small)
                                        Button("Import Cluster…", systemImage: "photo.badge.plus") {
                                            importRequest = ImportSheetRequest(
                                                entries: cluster.entries,
                                                defaultAlbumTitle: cluster.suggestedAlbumTitle
                                            )
                                        }
                                        .controlSize(.small)
                                    }
                                    Divider()
                                    ForEach(cluster.entries) { entry in
                                        indexedEntryRow(entry)
                                    }
                                }
                                .padding(SjelSpacing.xs)
                            }
                        }
                    }
                    .padding(SjelSpacing.l)
                }
            }
        }
    }

    private var indexToolbar: some View {
        HStack(spacing: SjelSpacing.m) {
            if let summary = indexResult?.summary {
                Text("\(summary.totalFiles) indexed · \(summary.reusedFromCache) cached · \(summary.newlyIndexed) new"
                     + (summary.prunedMissing > 0 ? " · \(summary.prunedMissing) pruned" : ""))
                    .font(.callout)
                    .foregroundStyle(SjelText.secondary)
            } else {
                Text("Persistent index saved in Application Support.")
                    .font(.callout)
                    .foregroundStyle(SjelText.secondary)
            }
            if let importStatusMessage {
                Text("· \(importStatusMessage)")
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            Spacer()
            if mode == .index {
                Toggle("Cross-folder only", isOn: $crossFolderOnly)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
            }
            Button("Refresh Index", systemImage: "arrow.clockwise") {
                indexNonce &+= 1
            }
            .controlSize(.small)
            .disabled(indexing || scan == nil)
            if !selectedImportPaths.isEmpty {
                Button("Clear (\(selectedImportPaths.count))") {
                    selectedImportPaths.removeAll()
                }
                .controlSize(.small)
            }
            Button("Import Selected to Photos (\(selectedImportEntries.count))…", systemImage: "photo.badge.plus") {
                importRequest = ImportSheetRequest(
                    entries: selectedImportEntries,
                    defaultAlbumTitle: scan?.url.lastPathComponent ?? ""
                )
            }
            .controlSize(.small)
            .buttonStyle(.glassProminent)
            .disabled(selectedImportEntries.isEmpty || indexing)
            .help("Explicit opt-in: copies selected files into Apple Photos preserving capture date and GPS. Originals are never deleted.")
        }
        .padding(.horizontal, SjelSpacing.l)
        .padding(.vertical, SjelSpacing.s)
    }

    private func indexedEntryRow(_ entry: IndexedMediaEntry) -> some View {
        HStack(spacing: SjelSpacing.s) {
            Toggle("", isOn: Binding(
                get: { selectedImportPaths.contains(entry.path) },
                set: { checked in
                    if checked { selectedImportPaths.insert(entry.path) }
                    else { selectedImportPaths.remove(entry.path) }
                }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()

            Image(systemName: entry.kind == .video ? "film" : "photo")
                .foregroundStyle(SjelText.secondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.relativePath)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                HStack(spacing: SjelSpacing.s) {
                    Text(ByteCountFormatter.string(fromByteCount: entry.fileSize, countStyle: .file))
                    if let duration = entry.duration {
                        Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
                    }
                    Text(entry.effectiveDate.formatted(date: .abbreviated, time: .shortened))
                    if entry.location != nil {
                        Label("GPS", systemImage: "location.fill")
                    }
                }
                .font(.caption)
                .foregroundStyle(SjelText.secondary)
            }
            Spacer()
            Button("Reveal", systemImage: "magnifyingglass") {
                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
            .help("Show in Finder")
        }
    }

    private func clusterTitle(_ cluster: MediaEventCluster) -> String {
        let sameDay = Calendar.current.isDate(cluster.startDate, inSameDayAs: cluster.endDate)
        if sameDay {
            let day = cluster.startDate.formatted(date: .abbreviated, time: .omitted)
            let start = cluster.startDate.formatted(date: .omitted, time: .shortened)
            let end = cluster.endDate.formatted(date: .omitted, time: .shortened)
            return start == end ? "\(day) · \(start)" : "\(day) · \(start)–\(end)"
        }
        return "\(cluster.startDate.formatted(date: .abbreviated, time: .omitted)) – \(cluster.endDate.formatted(date: .abbreviated, time: .omitted))"
    }

    private func clusterSubtitle(_ cluster: MediaEventCluster) -> String {
        var parts: [String] = []
        if cluster.videoCount > 0 {
            parts.append(cluster.videoCount == 1 ? "1 video" : "\(cluster.videoCount) videos")
        }
        if cluster.photoCount > 0 {
            parts.append(cluster.photoCount == 1 ? "1 photo" : "\(cluster.photoCount) photos")
        }
        if cluster.totalVideoDuration > 0 {
            parts.append(Duration.seconds(cluster.totalVideoDuration).formatted(.time(pattern: .minuteSecond)))
        }
        parts.append(ByteCountFormatter.string(fromByteCount: cluster.totalBytes, countStyle: .file))
        if let loc = cluster.centerLocation {
            parts.append(String(format: "GPS %.3f, %.3f", loc.latitude, loc.longitude))
        }
        return parts.joined(separator: " · ")
    }

    private func runRecursiveIndex(for folderURL: URL) async {
        indexing = true
        indexError = nil
        indexProgressText = "Scanning subfolders…"
        let storeURL = FolderMediaIndex.defaultURL(for: folderURL, stateDirectory: SjelPaths.photoReviewState)
        let worker = Task.detached(priority: .userInitiated) {
            let access = folderURL.startAccessingSecurityScopedResource()
            defer { if access { folderURL.stopAccessingSecurityScopedResource() } }
            return try await FolderMediaIndexer.index(root: folderURL, storeURL: storeURL) { done, total in
                Task { @MainActor in
                    if total > 0 {
                        indexProgressText = "Indexing \(done) of \(total) files…"
                    }
                }
            }
        }
        do {
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, scan?.url == folderURL else { return }
            indexResult = result
            selectedImportPaths = selectedImportPaths.intersection(result.index.entries.keys)
        } catch {
            guard !Task.isCancelled, scan?.url == folderURL else { return }
            indexError = error.localizedDescription
        }
        indexing = false
        indexProgressText = nil
    }

    private func begin(_ selection: Selection) {
        let folderChanged = scan?.url != selection.url
        report = nil; error = nil; selected = nil; rotations = [:]
        showReviewed = false; showBatchFiles = false
        if folderChanged {
            indexResult = nil
            indexError = nil
            indexNonce = 0
            selectedImportPaths = []
            importStatusMessage = nil
        }
        scan = selection
    }

    private func persist(_ updated: FolderReview.Progress) {
        guard let scan else { return }
        do {
            if updated != progress { try store.save(updated, for: scan.url) }
            progress = updated
            error = nil
        } catch {
            self.error = "Progress could not be saved: \(error.localizedDescription)"
        }
    }

    private func summary(_ report: FolderReview.Report) -> String {
        let range = report.batchRange
        if range.isEmpty { return "No eligible files · \(report.skipped) skipped" }
        return "Files \(range.lowerBound + 1)–\(range.upperBound) of \(report.total) · \(report.checked) checked · \(report.unreadable) unreadable · \(report.skipped) skipped"
    }

    private func batchBar(_ report: FolderReview.Report) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            HStack {
                Text(summary(report)).font(.callout).foregroundStyle(SjelText.secondary)
                Spacer()
                Toggle("Show reviewed", isOn: $showReviewed).toggleStyle(.checkbox)
                    .onChange(of: showReviewed) { if !visiblePairs.contains(where: { $0.id == selected }) { selected = visiblePairs.first?.id } }
                if let scan {
                    Button("First Batch") { begin(Selection(url: scan.url, useSaved: false)) }.disabled(report.batchRange.lowerBound == 0)
                    if let next = report.next { Button("Next Batch") { begin(Selection(url: scan.url, start: next, useSaved: false)) } }
                }
            }
            Text(report.restarted ? "Folder changed; restarted at the first batch. Unchanged decisions are still saved."
                 : "Only files within this batch are compared. Starting another batch doesn't mark unread pairs as reviewed.")
                .font(.callout).foregroundStyle(SjelText.secondary)
            if let error { Text(error).foregroundStyle(.primary) }
            DisclosureGroup("Batch files and read failures", isExpanded: $showBatchFiles) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(report.reviewedNames, id: \.self) { Text("Checked: \($0)") }
                        ForEach(report.unreadableNames, id: \.self) { Text("Unreadable: \($0)") }
                    }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 130)
            }
        }.padding(SjelSpacing.m)
    }

    private func stepPair(_ delta: Int) {
        let pairs = visiblePairs
        guard !pairs.isEmpty else { return }
        let idx = pairs.firstIndex { $0.id == selected } ?? 0
        let next = min(max(0, idx + delta), pairs.count - 1)
        selected = pairs[next].id
    }

    private func toggleReview(_ pair: FolderReview.Pair) {
        var updated = progress
        if updated.reviewed.remove(pair.reviewKey) == nil { updated.reviewed.insert(pair.reviewKey) }
        if let report { updated.cursor = report.cursor }
        persist(updated)
        if !visiblePairs.contains(where: { $0.id == selected }) { selected = visiblePairs.first?.id }
    }

    private func comparison(_ pair: FolderReview.Pair) -> some View {
        let pairs = visiblePairs
        let index = pairs.firstIndex { $0.id == pair.id } ?? 0
        let neighbors = [index - 1, index + 1].compactMap { pairs.indices.contains($0) ? pairs[$0] : nil }
        return ScrollView {
            VStack(alignment: .leading, spacing: SjelSpacing.m) {
                Text(pair.evidence.rawValue).font(.title2.bold())
                Text(pair.audio ?? "Only same file bytes establish an exact duplicate. All other matches need review.")
                    .foregroundStyle(SjelText.secondary)
                HStack(spacing: SjelSpacing.m) {
                    Button(progress.reviewed.contains(pair.reviewKey) ? "Undo Review Mark (K)" : "Reviewed — Keep Both (K)") { toggleReview(pair) }
                    Text("↑/↓ or J to navigate pairs")
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                }
                FolderComparisonView(pair: pair, neighbors: neighbors, rotations: rotations)
                    .frame(height: 490)
                HStack(alignment: .top, spacing: SjelSpacing.l) {
                    item(pair.first)
                    item(pair.second)
                }
            }.padding(SjelSpacing.l)
        }
    }

    private func item(_ item: FolderReview.Item) -> some View {
        let quarters = rotations[item.url, default: 0]
        return VStack(alignment: .leading, spacing: SjelSpacing.s) {
            Text(item.url.lastPathComponent).font(.headline).textSelection(.enabled)
            if let duration = item.duration { Text("Duration: \(duration, specifier: "%.2f") s").font(.callout) }
            if let capture = item.captureTime { Text("EXIF capture: \(capture)").font(.callout).textSelection(.enabled) }
            if !item.companions.isEmpty {
                Text("Companions (name or Live Photo ID): \(item.companions.joined(separator: ", "))")
                    .font(.callout).foregroundStyle(SjelText.secondary).textSelection(.enabled)
            }
            if let quality = item.aesthetics {
                Text("Vision quality hint: \(quality, specifier: "%.3f")").font(.callout).foregroundStyle(SjelText.secondary)
            }
            HStack {
                Button("Open Original", systemImage: "arrow.up.right.square") { NSWorkspace.shared.open(item.url) }
                if item.duration != nil {
                    Button("Rotate Preview", systemImage: "rotate.right") { rotations[item.url] = (quarters + 1) % 4 }
                }
            }
            ForEach(Array(item.frames.filter { $0.seconds != nil }.enumerated()), id: \.offset) { _, frame in
                VStack(alignment: .leading, spacing: 3) {
                    Image(decorative: frame.image, scale: 1)
                        .resizable().scaledToFit()
                        .frame(width: quarters.isMultiple(of: 2) ? 280 : 195,
                               height: quarters.isMultiple(of: 2) ? 195 : 280)
                        .rotationEffect(.degrees(Double(quarters * 90)))
                        .frame(width: 280, height: 195)
                    if let time = frame.seconds { Text("\(time, specifier: "%.2f") s").font(.caption) }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PhotoImportConfirmationSheet: View {
    let entries: [IndexedMediaEntry]
    let onDone: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var albumTitle: String
    @State private var addToAlbum = true
    @State private var importing = false
    @State private var error: String?

    init(entries: [IndexedMediaEntry], defaultAlbumTitle: String, onDone: @escaping (String) -> Void) {
        self.entries = entries
        self.onDone = onDone
        _albumTitle = State(initialValue: defaultAlbumTitle)
    }

    private var importItems: [PhotoImportItem] {
        entries.map { entry in
            PhotoImportItem(
                url: entry.url,
                isVideo: entry.kind == .video,
                creationDate: entry.captureDate ?? entry.effectiveDate,
                latitude: entry.location?.latitude,
                longitude: entry.location?.longitude
            )
        }
    }

    private var plan: Result<PhotoImportPlan, any Error> {
        Result {
            try PhotoImportPlan(
                items: importItems,
                albumTitle: addToAlbum ? albumTitle : nil
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            Text("Import Selected Media to Photos").font(.title2.bold())
            Text("Copies the selected files into Apple Photos while preserving capture dates and GPS coordinates. Original files on disk are never moved or deleted.")
                .font(.callout)
                .foregroundStyle(SjelText.secondary)

            if case .success(let validPlan) = plan {
                GroupBox {
                    VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                        Text("\(validPlan.items.count) \(validPlan.items.count == 1 ? "file" : "files") (\(validPlan.videoCount) videos · \(validPlan.photoCount) photos)")
                            .font(.callout.weight(.medium))
                        Text("Preserves capture date on \(validPlan.datedCount) · GPS location on \(validPlan.geotaggedCount)")
                            .font(.callout)
                            .foregroundStyle(SjelText.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(SjelSpacing.xs)
                }
            }

            Toggle("Also add imported items to a Photos album", isOn: $addToAlbum)
                .toggleStyle(.checkbox)
                .disabled(importing)

            if addToAlbum {
                TextField("Album name", text: $albumTitle, prompt: Text("Enter an album name"))
                    .textFieldStyle(.roundedBorder)
                    .disabled(importing)
                Text("Adds to an existing regular album of the same name, or creates a new one.")
                    .font(.callout)
                    .foregroundStyle(SjelText.secondary)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(entries) { entry in
                        Text(entry.relativePath)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 130)
            .padding(SjelSpacing.xs)
            .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))

            if let error {
                Text(error).foregroundStyle(.primary).font(.callout).textSelection(.enabled)
            }

            Divider()
            HStack {
                Spacer()
                if importing { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.disabled(importing)
                Button("Import to Photos") { performImport() }
                    .buttonStyle(.glassProminent)
                    .disabled(importing || (try? plan.get()) == nil)
            }
        }
        .padding(SjelSpacing.xl)
        .buttonStyle(.glass)
        .background(SjelSurface.canvas)
        .frame(width: 520)
        .interactiveDismissDisabled(importing)
    }

    private func performImport() {
        guard !importing, let validPlan = try? plan.get() else { return }
        importing = true
        error = nil
        Task {
            defer { importing = false }
            do {
                let result = try await PhotoLibraryImporter.importPlan(validPlan)
                let albumNote = result.albumTitle.map { " → album “\($0)”" } ?? ""
                onDone("Imported \(result.importedAssetIDs.count) items\(albumNote).")
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
