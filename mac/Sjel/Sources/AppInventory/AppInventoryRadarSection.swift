import AppKit
import SjelKit
import SwiftUI

extension AppInventoryView {
    var shownRadarItems: [ToolingRadarItem] {
        snapshot.radarItems.filter {
            (radarStatusFilter == "All" || $0.status == radarStatusFilter) && matchesSearch($0.tool, $0.category, $0.replaces, $0.notes)
        }
    }

    var shownDiscoveries: [FeedTriageRadarItem] {
        snapshot.feedTriageItems.filter { item in matchesSearch(item.title, item.feed, item.whyMatched.joined(separator: " ")) }
    }

    var radarHeader: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            sectionHeader("Tooling Radar & Watchlist", detail: "Obsidian-backed watchlist (Tooling-Radar.md) + top ranked picks from feed-triage.") {
                Button("Add Tool", systemImage: "plus") { radarSheetPrefill = AddRadarItemSheet.Prefill() }
                    .buttonStyle(.glassProminent)
                    .fixedSize()
                Button("Open in Obsidian") { openRadarInObsidian() }.fixedSize()
            }
            radarAuditBar
            chipRow {
                ForEach(["All", "watching", "trying", "adopted", "passed"], id: \.self) { status in
                    SjelChip(status.capitalized, isSelected: radarStatusFilter == status) { radarStatusFilter = status }
                }
            }
        }
    }

    /// Audits a tool before you install it, or puts it on the watchlist.
    private var radarAuditBar: some View {
        let input = radarAuditInput.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: SjelSpacing.s) {
            Image(systemName: "magnifyingglass.circle.fill").foregroundStyle(Color.accentColor).accessibilityHidden(true)
            TextField("Audit before installing: paste GitHub URL, Brew formula, or tool name…", text: $radarAuditInput)
                .textFieldStyle(.roundedBorder)
            Group {
                agentButton("Audit", mode: ["audit", input], help: "Opens an agent that audits this tool before you install it.")
                Button("Watch…") {
                    let isURL = input.hasPrefix("http://") || input.hasPrefix("https://")
                    radarSheetPrefill = AddRadarItemSheet.Prefill(
                        tool: isURL ? (URL(string: input)?.lastPathComponent ?? input) : input,
                        brew: isURL ? "" : input,
                        url: isURL ? input : ""
                    )
                }
            }
            .disabled(input.isEmpty)
        }
        .padding(.horizontal, SjelSpacing.l)
    }

    @ViewBuilder
    var radarContent: some View {
        actionNotices
        let items = shownRadarItems, discoveries = shownDiscoveries
        let marked = markedItem, installed = snapshot.installedNames
        if snapshot.radarItems.isEmpty && snapshot.feedTriageItems.isEmpty {
            emptyList("Your Tooling Radar is empty", "binoculars",
                      "Click Add Tool to track tools you want to evaluate, or run `feed-triage fetch` to pull ranked discoveries from your feeds.")
        } else if items.isEmpty && discoveries.isEmpty {
            if search.isEmpty { emptyList("No tools with this status", "binoculars", "Choose another status above.") } else { noSearchMatches }
        } else {
            if !items.isEmpty {
                rowCard("Watchlist (\(items.count))") { ForEach(items) { radarRow($0, marked: marked, installed: installed) } }
            }
            if !discoveries.isEmpty {
                rowCard("Discoveries from Feed Triage (\(discoveries.count))") { ForEach(discoveries) { feedRow($0, marked: marked) } }
            }
        }
    }

    /// An empty name is never installed.
    private func isInstalled(_ item: ToolingRadarItem, in installed: Set<String>) -> Bool {
        [item.tool, item.brew].contains { !$0.isEmpty && installed.contains($0.lowercased()) }
    }

    private func replacesText(_ item: ToolingRadarItem, installed: Set<String>) -> String? {
        item.replaces.isEmpty ? nil : "Replaces \(item.replaces)\(installed.contains(item.replaces.lowercased()) ? " (installed)" : "")"
    }

    private func statusColor(_ item: ToolingRadarItem) -> Color {
        item.status == "adopted" ? .green : (item.status == "trying" ? .blue : .orange)
    }

    private func radarRow(_ item: ToolingRadarItem, marked: InspectedItem?, installed: Set<String>) -> some View {
        let isInstalled = isInstalled(item, in: installed)
        let detail = [item.status, item.category, isInstalled ? "installed" : nil, replacesText(item, installed: installed), item.notes]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return inspectorRow(item.tool, detail: detail, systemImage: isInstalled ? "checkmark.circle" : "binoculars", tint: statusColor(item),
                            isSelected: marked == .radar(item.id)) { inspect(.radar(item.id)) }
    }

    func radarInspector(_ item: ToolingRadarItem) -> some View {
        let installed = snapshot.installedNames
        let isInstalled = isInstalled(item, in: installed)
        return VStack(alignment: .leading, spacing: SjelSpacing.l) {
            inspectorTitle(item.tool)
            FinanceFlow(spacing: 6) {
                badge(item.category, .secondary)
                badge(item.status, statusColor(item))
                if isInstalled { badge("Installed ✓", .green) }
                if let replaces = replacesText(item, installed: installed) { badge(replaces, installed.contains(item.replaces.lowercased()) ? .purple : .secondary) }
            }
            if !item.notes.isEmpty {
                inspectorSection("Notes") { Text(item.notes).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
            if let url = URL(string: item.url) { Link(item.url, destination: url).buttonStyle(.sjelLink).lineLimit(1) }
            inspectorActions {
                agentButton("Audit", mode: ["audit", item.url.isEmpty ? item.tool : item.url], help: "Opens an agent that audits this tool.")
                if !item.brew.isEmpty && !isInstalled {
                    Button("Install via Brew…") { pendingRemediation = .brewInstall(package: item.brew, isCask: item.category == "App") }
                }
                Button("Edit") {
                    radarSheetPrefill = AddRadarItemSheet.Prefill(
                        tool: item.tool, category: item.category, status: item.status, replaces: item.replaces,
                        brew: item.brew, url: item.url, notes: item.notes
                    )
                }
            }
        }
    }

    private func feedRow(_ item: FeedTriageRadarItem, marked: InspectedItem?) -> some View {
        inspectorRow(item.title, detail: ([item.feed] + item.whyMatched.prefix(4)).filter { !$0.isEmpty }.joined(separator: " · "),
                     systemImage: "newspaper", tint: .secondary, isSelected: marked == .feed(item.id)) { inspect(.feed(item.id)) }
    }

    func feedInspector(_ item: FeedTriageRadarItem) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.l) {
            inspectorTitle(item.title)
            if !item.feed.isEmpty { Text(item.feed).foregroundStyle(SjelText.secondary) }
            if !item.whyMatched.isEmpty {
                FinanceFlow(spacing: 6) { ForEach(item.whyMatched.prefix(4), id: \.self) { badge($0, .blue) } }
            }
            if let url = URL(string: item.url) { Link(item.url, destination: url).buttonStyle(.sjelLink).lineLimit(1) }
            inspectorActions {
                Button("Watch…") {
                    radarSheetPrefill = AddRadarItemSheet.Prefill(
                        tool: item.title, category: "CLI", status: "watching", url: item.url, notes: "From \(item.feed)"
                    )
                }
                if !item.url.isEmpty {
                    Button("Audit with \(securityAgent.label)") { runSecurityAgent(["audit", item.url]) }
                }
                Button("Dismiss") {
                    Task {
                        try? await SecurityRemediationRunner.decideFeedItem(id: item.id, keep: false)
                        snapshot.feedTriageItems.removeAll { $0.id == item.id }
                    }
                }
            }
        }
    }

    private func openRadarInObsidian() {
        var components = URLComponents(string: "obsidian://open")!
        components.queryItems = [
            URLQueryItem(name: "vault", value: SjelPaths.vault.lastPathComponent),
            URLQueryItem(name: "file", value: "\(AppInventoryScanner.securityRelativePath)/Tooling-Radar"),
        ]
        if let url = components.url { NSWorkspace.shared.open(url) }
    }
}
