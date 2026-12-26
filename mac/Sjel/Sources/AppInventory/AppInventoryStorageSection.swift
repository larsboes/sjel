import AppKit
import Charts
import SjelKit
import SwiftUI

/// The Storage tab: the largest locations as a chart, then one line per location. Sjel deletes nothing here.
extension AppInventoryView {
    var storageHeader: some View {
        let volume = storageReport.flatMap { report in
            report.volumeFree.flatMap { free in report.volumeCapacity.map { "Home volume: \(StorageReport.format(free)) free of \(StorageReport.format($0))" } }
        }
        return sectionHeader("Storage Review", detail: volume ?? "Measure apps, developer storage, caches and retained data. Nothing is deleted.") {
            Button(storageLoading ? "Scanning…" : "Scan Storage") {
                Task {
                    storageLoading = true
                    storageReport = await StorageScanner.scan(configuration: SjelPaths.macProject.appending(path: "storage.json"))
                    storageLoading = false
                }
            }
            .buttonStyle(.glassProminent)
            .disabled(storageLoading)
        }
    }

    var shownStorageItems: [StorageLocationItem] {
        (storageReport?.items ?? []).filter { item in
            let location = item.location
            return matchesSearch(location.name, location.owner, location.kind.rawValue, location.url.path)
        }
    }

    @ViewBuilder
    var storageContent: some View {
        if let report = storageReport { storageNotices(report) }
        if storageLoading {
            loadingList("Measuring allocated disk space…")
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
