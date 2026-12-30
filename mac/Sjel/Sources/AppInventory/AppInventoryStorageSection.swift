import AppKit
import Charts
import SjelKit
import SwiftUI

/// The Storage tab: a map or a list of the largest locations, and the clean-up lists (`StorageCleanupView.swift`).
extension AppInventoryView {
    enum StorageMode: String, CaseIterable, Identifiable {
        case map = "Map"
        case list = "List"
        case cleanup = "Clean Up"
        var id: String { rawValue }
    }

    static let storageModeDefaultsKey = "sjel.storage.mode"

    var storageHeader: some View {
        sectionHeader("Storage Review", detail: storageSummary) {
            Picker("View", selection: $storageMode) {
                ForEach(StorageMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("sjel.apps.storageMode")
            .onAppear {
                #if DEBUG
                if isSnapshot { return }
                #endif
                if let mode = UserDefaults.standard.string(forKey: Self.storageModeDefaultsKey).flatMap(StorageMode.init) { storageMode = mode }
            }
            .onChange(of: storageMode) { _, mode in
                #if DEBUG
                if isSnapshot { return }
                #endif
                // Clean Up is a visit. The page opens with the map or the list again.
                if mode == .cleanup { return }
                UserDefaults.standard.set(mode.rawValue, forKey: Self.storageModeDefaultsKey)
            }
            if storageMode == .cleanup { storageCleanupControls } else { scanButton }
        }
    }

    private var scanButton: some View {
        Button(storageLoading ? "Scanning…" : "Scan Storage") {
            Task {
                storageLoading = true
                storageReport = await StorageScanner.scan(configuration: SjelPaths.macProject.appending(path: "storage.json"))
                storageMap = StorageMapState()
                storageLoading = false
            }
        }
        .buttonStyle(.glassProminent)
        .disabled(storageLoading)
    }

    private var storageSummary: String {
        if storageMode == .cleanup { return storageCleanupSummary }
        guard let report = storageReport, let free = report.volumeFree, let capacity = report.volumeCapacity else {
            return "Measure apps, developer storage, caches and retained data. Nothing is deleted."
        }
        let volume = "Home volume: \(StorageReport.format(free)) free of \(StorageReport.format(capacity))"
        // The list has this in its own block.
        guard showsStorageMap, let changes = report.changes, let change = changes.free else { return volume }
        return "\(volume) · \(StorageChanges.format(change)) since \(Self.storageDay(changes.since))"
    }

    private static func storageDay(_ date: Date) -> String { date.formatted(.dateTime.day().month(.abbreviated)) }

    var shownStorageItems: [StorageLocationItem] {
        (storageReport?.items ?? []).filter { item in
            let location = item.location
            return matchesSearch(location.name, location.owner, location.kind.rawValue, location.url.path)
        }
    }

    @ViewBuilder
    var storageContent: some View {
        if storageMode == .cleanup { storageCleanupContent } else { storageMeasured }
    }

    @ViewBuilder
    private var storageMeasured: some View {
        if let report = storageReport, !showsStorageMap { storageNotices(report) }
        if storageLoading {
            loadingList("Measuring allocated disk space…")
        } else if let report = storageReport, showsStorageMap {
            storageMapContent(report)
        } else if let report = storageReport {
            let items = shownStorageItems, marked = markedItem
            if !items.isEmpty {
                storageChart(items)
                rowCard { ForEach(items) { storageRow($0, marked: marked) } }
            } else if report.items.isEmpty {
                emptyList("No Storage Locations Found", "internaldrive", "The scan found no known location.")
            } else {
                noSearchMatches
            }
        } else {
            emptyList("Storage Not Scanned", "internaldrive", "Click Scan Storage to see what each location holds and where to review it.")
        }
    }

    // MARK: - Map

    var showsStorageMap: Bool {
        tab == .storage && storageMode == .map && !storageLoading && storageReport?.items.isEmpty == false
    }

    /// The items of the open level of the map.
    private var storageMapItems: [StorageLocationItem] {
        storageMap.levels.isEmpty ? storageMap.items(shownStorageItems)
            : storageMap.items([]).filter { matchesSearch($0.location.name, $0.location.owner, $0.location.kind.rawValue) }
    }

    func isStorageShown(_ id: String) -> Bool {
        if storageMode == .cleanup { return false }
        return showsStorageMap ? storageMap.isOpen(id) || storageMapItems.contains { $0.id == id } : shownStorageItems.contains { $0.id == id }
    }

    /// A location of the report, or a folder that the map opened.
    func storageItem(_ id: String) -> StorageLocationItem? {
        storageReport?.items.first { $0.id == id } ?? storageMap.levels.lazy.flatMap(\.items).first { $0.id == id }
    }

    @ViewBuilder
    private func storageMapContent(_ report: StorageReport) -> some View {
        if report.gaps > 0, storageMap.levels.isEmpty {
            noticeLine(report.configurationError ?? "Partial scan · \(sjelCount(report.gaps, "gap"))", systemImage: "exclamationmark.triangle", tint: .orange) {
                Button("Show in List") { storageMode = .list }
            }
        }
        if storageMap.levels.isEmpty, storageMap.opening == nil { storageLegend } else { storagePath }
        let items = storageMapItems
        ZStack {
            StorageMapView(
                items: items, level: storageMap.levels.count, isDeeper: storageMap.isDeeper, selected: selectedStorage,
                opening: storageMap.opening?.id,
                change: { id in
                    report.changes.flatMap { changes in
                        changes.entries.first { $0.path == id }.map { "\(StorageChanges.format($0.bytes)) since \(Self.storageDay(changes.since))" }
                    }
                },
                select: { id in
                    if navigator.current.isDetail { navigator.open(navigator.current.page) }
                    inspected = id.map(InspectedItem.storage)
                },
                open: openStorage, back: storageBack
            )
            if !items.contains(where: { ($0.bytes ?? 0) > 0 }) {
                Group {
                    if search.isEmpty { ContentUnavailableView("Nothing to Show", systemImage: "folder", description: Text("This folder uses no space that Sjel can measure.")) } else { noSearchMatches }
                }
                .allowsHitTesting(false)
            }
        }
        .frame(minHeight: 320, idealHeight: 520, maxHeight: .infinity)
        .task(id: storageMap.opening?.id) {
            guard let folder = storageMap.opening, let level = await StorageScanner.children(of: folder, in: report) else { return }
            withAnimation(SjelMotion.resolve(SjelMotion.open, reduceMotion: reduceMotion)) { storageMap.finish(level) }
        }
        if let level = storageMap.levels.last, !level.notes.isEmpty {
            Text(level.notes.joined(separator: " · ")).font(.footnote).foregroundStyle(SjelText.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var selectedStorage: String? {
        if case .storage(let id) = markedItem { id } else { nil }
    }

    private func openStorage(_ tile: StorageTile) {
        withAnimation(SjelMotion.resolve(SjelMotion.open, reduceMotion: reduceMotion)) {
            if let folder = tile.item {
                // The names inside the folder rarely match the search that found it.
                search = ""
                storageMap.open(folder)
            } else {
                storageMap.open(smaller: tile.smaller)
            }
        }
    }

    /// Up one level, with the folder that it left selected. In the overview it closes the inspector.
    private func storageBack() {
        guard storageMap.opening != nil || !storageMap.levels.isEmpty else { return inspected = nil }
        withAnimation(SjelMotion.resolve(SjelMotion.open, reduceMotion: reduceMotion)) {
            let left = storageMap.back()
            if inspected != nil, let left { inspected = .storage(left) }
        }
    }

    /// Names the colours, and keeps one of them.
    private var storageLegend: some View {
        let items = shownStorageItems
        let sizes = Dictionary(grouping: items) { StorageRemoval($0.location.kind) }.mapValues { $0.compactMap(\.bytes).reduce(0, +) }
        return FinanceFlow(spacing: 6, lineSpacing: 6) {
            StorageLegendButton(removal: nil, bytes: sizes.values.reduce(0, +), isSelected: storageMap.filter == nil) { filterStorage(nil) }
            ForEach(StorageRemoval.allCases.filter { sizes[$0, default: 0] > 0 || storageMap.filter == $0 }) { removal in
                StorageLegendButton(removal: removal, bytes: sizes[removal, default: 0], isSelected: storageMap.filter == removal) {
                    filterStorage(storageMap.filter == removal ? nil : removal)
                }
            }
        }
    }

    private func filterStorage(_ removal: StorageRemoval?) {
        withAnimation(SjelMotion.resolve(SjelMotion.open, reduceMotion: reduceMotion)) { storageMap.filter = removal }
    }

    /// The way back from an open folder.
    private var storagePath: some View {
        HStack(spacing: SjelSpacing.s) {
            Button("Back", systemImage: "chevron.left", action: storageBack)
                .labelStyle(.iconOnly).buttonStyle(.glass).help("Up one level (Esc)")
            ForEach(Array((["Overview"] + storageMap.levels.map(\.title)).enumerated()), id: \.offset) { depth, title in
                if depth > 0 { storagePathArrow }
                if depth == storageMap.levels.count, storageMap.opening == nil {
                    Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                } else {
                    Button(title) {
                        withAnimation(SjelMotion.resolve(SjelMotion.open, reduceMotion: reduceMotion)) { storageMap.go(to: depth) }
                    }
                    .buttonStyle(.sjelLink)
                }
            }
            if let opening = storageMap.opening {
                storagePathArrow
                Text(opening.location.name).fontWeight(.semibold).accessibilityLabel("Measuring \(opening.location.name)")
            }
            Spacer(minLength: 0)
            if let bytes = storageMap.levels.last?.items.compactMap(\.bytes).reduce(0, +), storageMap.opening == nil {
                Text(StorageReport.format(bytes)).monospacedDigit().foregroundStyle(SjelText.secondary)
            }
        }
        .font(.callout)
        .lineLimit(1)
        .truncationMode(.middle)
    }

    private var storagePathArrow: some View {
        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(SjelText.secondary).accessibilityHidden(true)
    }

    // MARK: - List

    @ViewBuilder
    private func storageNotices(_ report: StorageReport) -> some View {
        Text("\(StorageReport.format(report.measuredBytes)) measured across listed locations. Not an estimate of space you can free.")
            .font(.callout).foregroundStyle(SjelText.secondary)
        if let changes = report.changes { Self.storageChanges(changes) }
        let leftovers = report.items.filter { $0.location.kind == .leftover }
        if !leftovers.isEmpty {
            noticeLine("\(sjelCount(leftovers.count, "folder")) left by removed tools · \(StorageReport.format(leftovers.compactMap(\.bytes).reduce(0, +))). Search “removed” to list them.",
                       systemImage: "shippingbox", tint: .orange)
        }
        if report.gaps > 0 {
            noticeLine("Partial scan · \(sjelCount(report.gaps, "gap"))", systemImage: "exclamationmark.triangle", tint: .orange)
            ForEach(report.discoveryGaps, id: \.self) { Text($0).font(.callout).foregroundStyle(SjelText.secondary).textSelection(.enabled) }
        }
    }

    /// The largest changes since the last saved scan from before today.
    static func storageChanges(_ changes: StorageChanges) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            Text("Since \(changes.since.formatted(date: .abbreviated, time: .shortened))").font(.callout.weight(.semibold))
            if let free = changes.free { storageChange("Free space", free) }
            if let note = changes.note { Text(note).font(.callout).foregroundStyle(SjelText.secondary) }
            ForEach(changes.entries.prefix(5)) { storageChange($0.name, $0.bytes) }
            if let unexplained = changes.unexplained, abs(unexplained) >= StorageChanges.minimumBytes {
                storageChange("Unattributed change", unexplained)
            }
        }
    }

    private static func storageChange(_ name: String, _ bytes: Int64) -> some View {
        HStack(spacing: SjelSpacing.s) {
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: SjelSpacing.s)
            Text(StorageChanges.format(bytes)).monospacedDigit()
        }
        .font(.callout)
        .foregroundStyle(SjelText.secondary)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func storageChart(_ items: [StorageLocationItem]) -> some View {
        let largest = Array(items.filter { ($0.bytes ?? 0) > 0 }.prefix(6))
        if !largest.isEmpty {
            Chart(largest) { item in
                BarMark(x: .value("GB", Double(item.bytes ?? 0) / 1_000_000_000), y: .value("Location", item.location.name))
                    .foregroundStyle(Color.accentColor.gradient)
                    .cornerRadius(4)
                    .annotation(position: .trailing) {
                        Text(StorageReport.format(item.bytes ?? 0)).font(.caption2.monospacedDigit()).foregroundStyle(SjelText.secondary)
                    }
            }
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(preset: .extended, position: .leading) { AxisValueLabel() } }
            .frame(height: CGFloat(largest.count) * 26 + 12)
        }
    }

    private func storageRow(_ item: StorageLocationItem, marked: InspectedItem?) -> some View {
        let location = item.location
        let icon: (name: String, tint: Color) = item.firstGap != nil ? ("exclamationmark.triangle", .orange)
            : (location.kind == .leftover ? ("shippingbox", .orange) : ("folder", .secondary))
        return inspectorRow(location.name, detail: "\(location.owner) · \(location.kind.rawValue) · \(location.url.path)",
                            systemImage: icon.name, tint: icon.tint, isSelected: marked == .storage(item.id)) {
            inspect(.storage(item.id))
        } trailing: {
            Text(item.bytes.map(StorageReport.format) ?? "Not measured").font(.callout.monospacedDigit().weight(.semibold))
        }
    }

    func storageInspector(_ item: StorageLocationItem) -> some View {
        let location = item.location
        return VStack(alignment: .leading, spacing: SjelSpacing.l) {
            inspectorTitle(location.name)
            badge(location.kind.rawValue, location.kind == .leftover ? .orange : .secondary)
            inspectorSection("What to do") { Text(location.guidance).fixedSize(horizontal: false, vertical: true) }
            if let firstGap = item.firstGap { StatusLabel("\(sjelCount(item.gaps, "scan gap")) · \(firstGap)", tint: .orange) }
            inspectorFacts([
                ("Size", item.bytes.map(StorageReport.format) ?? "Not measured"), ("Owner", location.owner), ("Path", location.url.path),
            ])
            inspectorActions {
                switch location.handoff {
                case .application(let title, let bundleID):
                    if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                        Button(title) { NSWorkspace.shared.openApplication(at: app, configuration: .init()) }
                    }
                case .documentation(let url): Link("Instructions", destination: url)
                case nil: EmptyView()
                }
                Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([location.url]) }
            }
        }
    }
}
