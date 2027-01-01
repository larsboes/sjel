import AppKit
import ServiceManagement
import SwiftUI
import SjelKit

struct ServicesSnapshot: Decodable, Sendable {
    struct LoginItems: Decodable, Sendable {
        let note: String
        let settings: URL
    }

    struct Summary: Decodable, Sendable {
        let listeningProcesses: Int
        let nonLoopback: Int
        let devProcesses: Int
        let sjelServices: Int
        let backgroundServices: Int
        let attention: Int
    }

    let checkedAt: String
    let note: String
    let loginItems: LoginItems
    let summary: Summary
    let ports: [PortItem]
    var services: [ServiceItem]
    let running: RunningSnapshot?

    @concurrent static func read(_ data: Data) async throws -> Self {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var snapshot = try decoder.decode(Self.self, from: data)
        for index in snapshot.services.indices {
            snapshot.services[index].readPermission { SMAppService.statusForLegacyPlist(at: $0) }
        }
        return snapshot
    }
}

/// Processes grouped by app, and processes that need a decision. `services.py` finds and flags them.
struct RunningSnapshot: Decodable, Sendable {
    let processes: Int
    let memoryMb: Int
    let apps: [AppUsage]
    let attention: [RunningItem]
}

struct AppUsage: Decodable, Sendable, Identifiable, Hashable {
    let app: String
    let owner: String
    let processes: Int
    let memoryMb: Int
    let cpu: Double

    var id: String { app }
}

struct RunningItem: Decodable, Sendable, Identifiable, Hashable {
    let id: String
    let title: String
    let pid: Int
    let reason: String
    let explanation: String
    let memoryMb: Int
    let ageHours: Double
    let command: String
    let stopAction: StopAction?

    var reasonLabel: String { reason == "deleted-program" ? "Program deleted" : "Agent-started" }
}

struct PortEndpoint: Decodable, Sendable, Hashable {
    let proto: String
    let host: String
    let port: Int
    let exposure: String

    var label: String { "\(proto) \(host):\(port)" }
}

struct StopAction: Decodable, Sendable, Hashable, Identifiable {
    let kind: String
    let label: String
    let target: String
    let consequence: String
    let expectedName: String
    let destructive: Bool

    var id: String { "\(kind):\(target)" }
    var isSettingsLink: Bool { kind == "open-settings" }
}

struct PortItem: Decodable, Sendable, Identifiable, Hashable {
    let id: String
    let title: String
    let process: String
    let pid: Int
    let parent: String
    let startedVia: String
    let owner: String
    let endpoints: [PortEndpoint]
    let exposure: String
    let exposureNote: String
    let explanation: String
    let command: String
    let sjelSource: String
    let attention: Bool
    let stopAction: StopAction?
}

enum BackgroundPermission: String, Decodable, Sendable {
    case allowed = "Allowed"
    case approval = "Needs approval"
    case unregistered = "Not registered"
    case unknown = "Permission unknown"

    init(_ status: SMAppService.Status) {
        switch status {
        case .enabled: self = .allowed
        case .requiresApproval: self = .approval
        case .notRegistered: self = .unregistered
        case .notFound: self = .unknown
        @unknown default: self = .unknown
        }
    }
}

struct ServiceItem: Decodable, Sendable, Identifiable, Hashable {
    let id: String
    let title: String
    let label: String
    let kind: String
    let state: String
    let pid: Int?
    let owner: String
    let path: String
    let explanation: String
    let sjelSource: String
    let attention: Bool
    let stopAction: StopAction?
    let helperGroup: String
    private(set) var permission: BackgroundPermission?

    mutating func readPermission(_ status: (URL) -> SMAppService.Status) {
        guard kind == "launch-agent" || kind == "launch-daemon" else { return }
        permission = BackgroundPermission(status(URL(filePath: path)))
    }
}

private struct StopResponse: Decodable, Sendable {
    let ok: Bool
    let message: String
}

/// Python owns discovery and stop allowlists. The Mac reads permission once per refresh.
@MainActor @Observable
final class LocalServicesStore {
    private(set) var snapshot: ServicesSnapshot?
    private(set) var isLoading = false
    private(set) var stoppingID: String?
    private(set) var errorMessage: String?
    var bannerMessage: String?

    private static let scriptURL = SjelPaths.repoRoot.appending(path: "security/services.py")

    private static let environment: [String: String] = {
        let home = URL.homeDirectory.path
        // lsof is in /usr/sbin. Without it the port list is empty.
        let path = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        return ["PATH": path.joined(separator: ":"), "HOME": home]
    }()

    func refresh() async {
        isLoading = true
        defer { isLoading = false }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        do {
            let output = try await Self.run(["list", "--json", "--self-pid", String(selfPID)])
            guard output.exitCode == 0 else {
                errorMessage = output.stderrText.isEmpty ? "Services scan failed (exit \(output.exitCode))." : output.stderrText
                return
            }
            snapshot = try await ServicesSnapshot.read(output.stdout)
            errorMessage = nil
        } catch {
            errorMessage = "Could not load ports and services: \(error.localizedDescription)"
        }
    }

    func execute(_ action: StopAction) async {
        if action.isSettingsLink {
            if let url = URL(string: action.target) {
                NSWorkspace.shared.open(url)
            }
            return
        }
        stoppingID = action.id
        defer { stoppingID = nil }
        var args = ["stop", "--kind", action.kind, "--target", action.target]
        if !action.expectedName.isEmpty {
            args += ["--expected-name", action.expectedName]
        }
        do {
            let output = try await Self.run(args)
            if let response = try? JSONDecoder().decode(StopResponse.self, from: output.stdout) {
                if response.ok {
                    bannerMessage = response.message
                    errorMessage = nil
                } else {
                    errorMessage = response.message
                }
            } else if output.exitCode == 0 {
                bannerMessage = "Stopped \(action.target)."
                errorMessage = nil
            } else {
                errorMessage = output.stderrText.isEmpty ? "Stop action failed." : output.stderrText
            }
        } catch {
            errorMessage = "Stop action did not run: \(error.localizedDescription)"
        }
        await refresh()
    }

    private static func run(_ arguments: [String]) async throws -> Subprocess.Output {
        try await Subprocess.python([scriptURL.path] + arguments, environment: environment)
    }
}

struct LoginItemsRow: View {
    let items: ServicesSnapshot.LoginItems

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            if !items.note.isEmpty {
                Text(items.note)
                    .foregroundStyle(SjelText.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Link(destination: items.settings) {
                Label("Open Login Items", systemImage: "arrow.up.forward.app")
            }
            .accessibilityIdentifier("sjel.services.loginItems")
        }
        .font(.callout)
    }
}

struct ServicesView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case attention = "Dev & Alerts"
        case ports = "Ports"
        case sjel = "Sjel"
        case nonLoopback = "Non-Loopback"
        case background = "Background"
        case running = "Running"
        var id: String { rawValue }
    }

    private static let sharedStore = LocalServicesStore()
    @MainActor private static var loadState = CachedLoadState()
    @State private var store = sharedStore
    @State private var loadState = Self.loadState
    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var showMacOSPorts = false
    @State private var pendingStop: (title: String, action: StopAction)?

    private struct FilteredSections {
        let query: String
        let attentionPorts: [PortItem]
        let attentionServices: [ServiceItem]
        let runningAttention: [RunningItem]
        let appUsage: [AppUsage]
        let sjelServices: [ServiceItem]
        let appPorts: [PortItem]
        let otherServices: [ServiceItem]
        let macOSPorts: [PortItem]

        var isEmpty: Bool {
            attentionPorts.isEmpty && attentionServices.isEmpty
                && runningAttention.isEmpty && appUsage.isEmpty
                && sjelServices.isEmpty && appPorts.isEmpty
                && otherServices.isEmpty && macOSPorts.isEmpty
        }
    }

    private func computeSections() -> FilteredSections {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func matches(_ texts: [String]) -> Bool {
            guard !q.isEmpty else { return true }
            return texts.contains { $0.lowercased().contains(q) }
        }
        let ports = (store.snapshot?.ports ?? []).filter { item in
            let texts = [item.title, item.process, item.owner, item.explanation, item.command, item.startedVia]
                + item.endpoints.map(\.label)
            guard matches(texts) else { return false }
            switch filter {
            case .all, .ports: return true
            case .attention: return item.attention || item.owner == "dev"
            case .sjel: return item.owner == "sjel"
            case .nonLoopback: return item.exposure != "loopback"
            case .background, .running: return false
            }
        }
        let services = (store.snapshot?.services ?? []).filter { item in
            let texts = [item.title, item.label, item.owner, item.kind, item.state, item.explanation,
                         item.path, item.sjelSource, item.helperGroup, item.permission?.rawValue ?? ""]
            guard matches(texts) else { return false }
            switch filter {
            case .all, .background: return true
            case .attention: return item.attention || item.owner == "dev"
            case .sjel: return item.owner == "sjel"
            case .ports, .nonLoopback, .running: return false
            }
        }
        let showsRunning = [.all, .attention, .running].contains(filter)
        let runningAttention = showsRunning
            ? (store.snapshot?.running?.attention ?? []).filter {
                matches([$0.title, $0.reasonLabel, $0.explanation, $0.command])
            }
            : []
        let appUsage = (filter == .all || filter == .running)
            ? (store.snapshot?.running?.apps ?? []).filter { matches([$0.app, $0.owner]) }
            : []
        return FilteredSections(
            query: q,
            attentionPorts: ports.filter { $0.attention || $0.owner == "dev" },
            attentionServices: services.filter { $0.attention || $0.owner == "dev" },
            runningAttention: runningAttention,
            appUsage: appUsage,
            sjelServices: services.filter { $0.owner == "sjel" && !$0.attention },
            appPorts: ports.filter { $0.owner != "macos" && !$0.attention && $0.owner != "dev" },
            otherServices: services.filter { $0.owner != "sjel" && !$0.attention && $0.owner != "dev" },
            macOSPorts: ports.filter { $0.owner == "macos" && !$0.attention }
        )
    }

    var body: some View {
        let sections = computeSections()
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summaryCard
                filterBar

                if let banner = store.bannerMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(banner).font(.callout)
                        Spacer()
                        Button { store.bannerMessage = nil } label: {
                            Image(systemName: "xmark").font(.callout)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(SjelText.secondary)
                        .accessibilityLabel("Dismiss status message")
                    }
                    .padding(SjelSpacing.m)
                    .background(.green.opacity(0.10), in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                }

                if let error = store.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .padding(SjelSpacing.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                }

                if !sections.attentionPorts.isEmpty || !sections.attentionServices.isEmpty || !sections.runningAttention.isEmpty {
                    SjelCard {
                        sectionHeader("Dev Processes & Attention",
                                      count: sections.attentionPorts.count + sections.attentionServices.count + sections.runningAttention.count, tint: .orange)
                        ForEach(sections.runningAttention) { item in
                            RunningRow(item: item, stoppingID: store.stoppingID) { action in
                                triggerStop(title: item.title, action: action)
                            }
                            if item.id != sections.runningAttention.last?.id || !sections.attentionPorts.isEmpty || !sections.attentionServices.isEmpty { Divider() }
                        }
                        ForEach(sections.attentionPorts) { item in
                            PortRow(item: item, stoppingID: store.stoppingID) { action in
                                triggerStop(title: item.title, action: action)
                            }
                            if item.id != sections.attentionPorts.last?.id || !sections.attentionServices.isEmpty { Divider() }
                        }
                        ForEach(sections.attentionServices) { item in
                            ServiceRow(item: item, stoppingID: store.stoppingID) { action in
                                triggerStop(title: item.title, action: action)
                            }
                            if item.id != sections.attentionServices.last?.id { Divider() }
                        }
                    }
                }

                if !sections.appUsage.isEmpty {
                    SjelCard {
                        sectionHeader("Memory by App", count: sections.appUsage.count, tint: .purple)
                        Text("Resident memory and CPU from ps, summed over each app's processes. Quit apps in the app itself.")
                            .font(.callout)
                            .foregroundStyle(SjelText.secondary)
                        ForEach(sections.appUsage) { usage in
                            AppUsageRow(usage: usage)
                        }
                    }
                }

                if !sections.sjelServices.isEmpty {
                    SjelCard {
                        sectionHeader("Sjel Services", count: sections.sjelServices.count, tint: .teal)
                        ServiceRows(items: sections.sjelServices, searching: !sections.query.isEmpty,
                                    stoppingID: store.stoppingID, onStop: triggerStop)
                    }
                }

                if !sections.appPorts.isEmpty {
                    SjelCard {
                        sectionHeader("Listening Ports (Apps & Tools)", count: sections.appPorts.count, tint: .blue)
                        ForEach(sections.appPorts) { item in
                            PortRow(item: item, stoppingID: store.stoppingID) { action in
                                triggerStop(title: item.title, action: action)
                            }
                            if item.id != sections.appPorts.last?.id { Divider() }
                        }
                    }
                }

                if !sections.otherServices.isEmpty {
                    SjelCard {
                        sectionHeader("Background Services & Login Items", count: sections.otherServices.count, tint: .secondary)
                        ServiceRows(items: sections.otherServices, searching: !sections.query.isEmpty,
                                    stoppingID: store.stoppingID, onStop: triggerStop)
                    }
                }

                if !sections.macOSPorts.isEmpty {
                    SjelCard {
                        DisclosureGroup(isExpanded: Binding(
                            get: { showMacOSPorts || filter == .nonLoopback || !sections.query.isEmpty },
                            set: { showMacOSPorts = $0 }
                        )) {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(sections.macOSPorts) { item in
                                    Divider()
                                    PortRow(item: item, stoppingID: store.stoppingID) { action in
                                        triggerStop(title: item.title, action: action)
                                    }
                                }
                            }
                            .padding(.top, 6)
                        } label: {
                            HStack(spacing: 8) {
                                Text("macOS System Ports").font(.headline)
                                SjelStatusPill(text: "\(sections.macOSPorts.count)", tint: .secondary)
                                Spacer()
                                Text("AirPlay, Continuity, HomeKit, Device Sync")
                                    .font(.callout)
                                    .foregroundStyle(SjelText.secondary)
                            }
                        }
                    }
                }

                if store.snapshot != nil && sections.isEmpty {
                    ContentUnavailableView(
                        "No matching ports or services",
                        systemImage: "network.slash",
                        description: Text("Try clearing the filter or search query.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                }

                if let note = store.snapshot?.note {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(SjelSpacing.xl)
            .frame(maxWidth: 960, alignment: .leading)
        }
        .task {
            if store.snapshot == nil {
                await store.refresh()
                loadState.markLoaded()
                Self.loadState = loadState
            }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    Task {
                        await store.refresh()
                        loadState.markLoaded()
                        Self.loadState = loadState
                    }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(store.isLoading)
                .help(loadState.refreshHelp("Scan listening ports and services now"))
                .accessibilityIdentifier("sjel.services.refresh")
            }
        }
        .alert(
            pendingStop.map { "\($0.action.label): \($0.title)" } ?? "",
            isPresented: Binding(
                get: { pendingStop != nil },
                set: { if !$0 { pendingStop = nil } }
            ),
            presenting: pendingStop
        ) { pending in
            Button("Cancel", role: .cancel) { pendingStop = nil }
            Button(pending.action.label, role: .destructive) {
                let action = pending.action
                pendingStop = nil
                Task { await store.execute(action) }
            }
        } message: { pending in
            Text(pending.action.consequence)
        }
    }

    private func triggerStop(title: String, action: StopAction) {
        if action.isSettingsLink {
            Task { await store.execute(action) }
        } else {
            pendingStop = (title, action)
        }
    }

    private var summaryCard: some View {
        let s = store.snapshot?.summary
        let hasAttention = (s?.attention ?? 0) > 0
        return SjelCard {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: hasAttention ? "exclamationmark.circle.fill" : "checkmark.seal.fill")
                    .font(.title)
                    .foregroundStyle(hasAttention ? .orange : .green)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(headline).font(.headline)
                    if let s {
                        HStack(spacing: 6) {
                            SjelStatusPill(text: "\(s.listeningProcesses) listening", systemImage: "network", tint: .blue)
                            SjelStatusPill(text: "\(s.nonLoopback) non-loopback", tint: s.nonLoopback > 0 ? .orange : .secondary)
                            SjelStatusPill(text: "\(s.sjelServices) Sjel", tint: .teal)
                            SjelStatusPill(text: "\(s.backgroundServices) services", tint: .secondary)
                            if let running = store.snapshot?.running {
                                SjelStatusPill(text: "\(running.processes) processes · \(Self.memory(running.memoryMb))",
                                               systemImage: "memorychip", tint: .purple)
                            }
                        }
                    } else if store.isLoading {
                        Text("Inspecting listening sockets, launchd, and Login Items…")
                            .font(.callout)
                            .foregroundStyle(SjelText.secondary)
                    }
                }
                Spacer()
                if store.isLoading {
                    ProgressView().controlSize(.small)
                } else if let checked = store.snapshot?.checkedAt {
                    Text("Live · \(shortTime(checked))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(SjelText.secondary)
                }
            }
            if let items = store.snapshot?.loginItems {
                LoginItemsRow(items: items)
            }
        }
    }

    private var headline: String {
        guard let s = store.snapshot?.summary else {
            return store.isLoading ? "Checking local ports and services…" : "No live data yet"
        }
        if s.devProcesses > 0 && s.attention > s.devProcesses {
            return "\(s.devProcesses) dev \(s.devProcesses == 1 ? "process" : "processes") running and \(s.attention - s.devProcesses) stale \(s.attention - s.devProcesses == 1 ? "item" : "items")"
        }
        if s.devProcesses > 0 {
            return "\(s.devProcesses) local dev \(s.devProcesses == 1 ? "process" : "processes") listening"
        }
        if s.attention > 0 {
            return "\(s.attention) \(s.attention == 1 ? "item needs" : "items need") attention"
        }
        return "No leftover dev servers running"
    }

    private var filterBar: some View {
        HStack(spacing: 12) {
            Picker("Filter", selection: $filter) {
                ForEach(Filter.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            SjelFilterField(prompt: "Filter ports or services…", text: $search)
        }
    }

    private func sectionHeader(_ title: String, count: Int, tint: Color) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.headline)
            SjelStatusPill(text: "\(count)", tint: tint)
            Spacer()
        }
    }

    static func memory(_ megabytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(megabytes) * 1_048_576, countStyle: .memory)
    }

    private func shortTime(_ iso: String) -> String {
        if let tIndex = iso.firstIndex(of: "T") {
            let afterT = iso[iso.index(after: tIndex)...]
            return String(afterT.prefix(8))
        }
        return iso
    }
}

private struct PortRow: View {
    let item: PortItem
    let stoppingID: String?
    let onStop: (StopAction) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.title).font(.subheadline.weight(.semibold))
                        ownerPill(item.owner)
                        exposurePill(item.exposure)
                    }

                    // Compact endpoint chips
                    FlowChips(labels: item.endpoints.map(\.label))

                    Text(item.explanation)
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)

                    if item.exposure != "loopback" && !item.exposureNote.isEmpty {
                        Label(item.exposureNote, systemImage: item.exposure == "tailscale" ? "lock.shield" : "antenna.radiowaves.left.and.right")
                            .font(.callout)
                            .foregroundStyle(item.exposure == "tailscale" ? .blue : .orange)
                    }
                }

                Spacer(minLength: 8)

                if let action = item.stopAction {
                    actionButton(action)
                }
            }

            DisclosureGroup("Process details (PID \(item.pid) · \(item.startedVia))", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Parent: \(item.parent)").font(.callout).foregroundStyle(SjelText.secondary)
                    Text(item.command)
                        .font(.caption.monospaced())
                        .foregroundStyle(SjelText.secondary)
                        .textSelection(.enabled)
                }
                .padding(.top, 2)
            }
            .font(.callout)
            .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private func actionButton(_ action: StopAction) -> some View {
        let busy = stoppingID == action.id
        Button {
            onStop(action)
        } label: {
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Text(action.label)
            }
        }
        .buttonStyle(.glass)
        .tint(action.isSettingsLink ? .secondary : (item.owner == "dev" ? .orange : .red))
        .controlSize(.small)
        .disabled(busy)
    }
}

private struct RunningRow: View {
    let item: RunningItem
    let stoppingID: String?
    let onStop: (StopAction) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.title).font(.subheadline.weight(.semibold))
                        SjelStatusPill(text: item.reasonLabel, tint: item.reason == "deleted-program" ? .red : .orange)
                        SjelStatusPill(text: ServicesView.memory(item.memoryMb), tint: .secondary)
                        SjelStatusPill(text: String(format: "%.1f h", item.ageHours), tint: .secondary)
                    }
                    Text(item.explanation)
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                }
                Spacer(minLength: 8)
                if let action = item.stopAction {
                    let busy = stoppingID == action.id
                    Button { onStop(action) } label: {
                        if busy { ProgressView().controlSize(.small) } else { Text(action.label) }
                    }
                    .buttonStyle(.glass)
                    .tint(.red)
                    .controlSize(.small)
                    .disabled(busy)
                }
            }
            DisclosureGroup("Process details (PID \(item.pid))", isExpanded: $expanded) {
                Text(item.command)
                    .font(.caption.monospaced())
                    .foregroundStyle(SjelText.secondary)
                    .textSelection(.enabled)
                    .padding(.top, 2)
            }
            .font(.callout)
            .foregroundStyle(.tertiary)
        }
    }
}

private struct AppUsageRow: View {
    let usage: AppUsage

    var body: some View {
        HStack(spacing: 8) {
            Text(usage.app).font(.callout).lineLimit(1)
            ownerPill(usage.owner)
            Spacer()
            Text("\(usage.processes) \(usage.processes == 1 ? "process" : "processes")")
                .font(.callout)
                .foregroundStyle(SjelText.secondary)
            HStack(spacing: 3) {
                if usage.cpu >= 50 {
                    Image(systemName: "flame.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                }
                Text(String(format: "%.0f%% CPU", usage.cpu))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(usage.cpu >= 50 ? .orange : .secondary)
            }
            .frame(width: 78, alignment: .trailing)
            Text(ServicesView.memory(usage.memoryMb))
                .font(.callout.monospacedDigit())
                .frame(width: 80, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

struct ServiceRows: View {
    let items: [ServiceItem]
    let searching: Bool
    let stoppingID: String?
    let onStop: (String, StopAction) -> Void

    // Keep the scanner's order. Search shows matching rows without another click.
    var groups: [[ServiceItem]] {
        var index: [String: Int] = [:]
        var result: [[ServiceItem]] = []
        for item in items {
            if searching || item.helperGroup.isEmpty {
                result.append([item])
            } else if let i = index[item.helperGroup] {
                result[i].append(item)
            } else {
                index[item.helperGroup] = result.count
                result.append([item])
            }
        }
        return result
    }

    var body: some View {
        let rows = groups
        ForEach(rows, id: \.first?.id) { group in
            if let first = group.first {
                if group.count > 1 {
                    DisclosureGroup {
                        ForEach(group) { item in
                            row(item).padding(.vertical, SjelSpacing.s)
                            if item.id != group.last?.id { Divider() }
                        }
                    } label: {
                        HStack {
                            Text(first.helperGroup).font(.headline)
                            Text("\(group.count) helpers · \(group.filter { $0.state == "running" }.count) running")
                                .foregroundStyle(SjelText.secondary)
                            Spacer()
                            let allowed = group.filter { $0.permission == .allowed }.count
                            let unknown = group.filter { $0.permission == .unknown }.count
                            SjelStatusPill(text: unknown > 0 ? "\(allowed) allowed · \(unknown) unknown" : "\(allowed) of \(group.count) allowed",
                                           tint: allowed == group.count ? .teal : .orange)
                        }
                    }
                } else {
                    row(first)
                }
                if first.id != rows.last?.first?.id { Divider() }
            }
        }
    }

    private func row(_ item: ServiceItem) -> some View {
        ServiceRow(item: item, stoppingID: stoppingID) { onStop(item.title, $0) }
    }
}

private struct ServiceRow: View {
    let item: ServiceItem
    let stoppingID: String?
    let onStop: (StopAction) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.subheadline.weight(.semibold))
                    HStack(spacing: 6) {
                        ownerPill(item.owner)
                        statePill(item.state, pid: item.pid)
                        SjelStatusPill(text: kindLabel(item.kind), tint: .secondary)
                        if let permission = item.permission {
                            SjelStatusPill(text: permission.rawValue,
                                           tint: permission == .allowed ? .teal : .orange)
                                .help("Background permission from macOS, independent of whether the helper is running.")
                        }
                    }

                    Text(item.explanation)
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)

                    if !item.sjelSource.isEmpty {
                        Label("Sjel source: \(item.sjelSource)", systemImage: "folder")
                            .font(.caption.monospaced())
                            .foregroundStyle(.teal)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    if item.path.hasPrefix("/") && FileManager.default.fileExists(atPath: item.path) {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                        } label: {
                            Image(systemName: "finder")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Reveal \(item.title) in Finder")
                        .help("Reveal \(item.path) in Finder")
                    }
                    if let action = item.stopAction {
                        let busy = stoppingID == action.id
                        Button {
                            onStop(action)
                        } label: {
                            if busy {
                                ProgressView().controlSize(.small)
                            } else {
                                Text(action.label)
                            }
                        }
                        .buttonStyle(.glass)
                        .tint(action.isSettingsLink ? .secondary : .orange)
                        .controlSize(.small)
                        .disabled(busy)
                    }
                }
            }

            if !item.path.isEmpty && item.path != "(null)" {
                DisclosureGroup("Path & label (\(item.label))", isExpanded: $expanded) {
                    Text(item.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(SjelText.secondary)
                        .textSelection(.enabled)
                        .padding(.top, 2)
                }
                .font(.callout)
                .foregroundStyle(.tertiary)
            }
        }
    }

    private func kindLabel(_ kind: String) -> String {
        switch kind {
        case "launch-agent": "LaunchAgent"
        case "launch-daemon": "LaunchDaemon"
        case "login-item": "Login Item"
        case "brew": "Homebrew"
        case "docker": "Docker"
        default: kind
        }
    }
}

private struct FlowChips: View {
    let labels: [String]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(labels.prefix(6), id: \.self) { label in
                Text(label)
                    .font(.caption.monospaced())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: SjelRadius.chip))
                    .textSelection(.enabled)
            }
            if labels.count > 6 {
                Text("+\(labels.count - 6) more")
                    .font(.callout)
                    .foregroundStyle(SjelText.secondary)
            }
        }
    }
}

@MainActor
private func ownerPill(_ owner: String) -> some View {
    switch owner {
    case "sjel": SjelStatusPill(text: "Sjel", tint: .teal)
    case "dev": SjelStatusPill(text: "Dev", tint: .orange)
    case "macos": SjelStatusPill(text: "macOS", tint: .secondary)
    default: SjelStatusPill(text: "Third-Party", tint: .indigo)
    }
}

@MainActor
private func exposurePill(_ exposure: String) -> some View {
    switch exposure {
    case "loopback": SjelStatusPill(text: "Loopback", tint: .green)
    case "tailscale": SjelStatusPill(text: "Tailscale", tint: .blue)
    default: SjelStatusPill(text: "All Interfaces", tint: .orange)
    }
}

@MainActor
private func statePill(_ state: String, pid: Int?) -> some View {
    switch state {
    case "running":
        SjelStatusPill(text: pid.map { "Running (\($0))" } ?? "Running", tint: .green)
    case "loaded":
        SjelStatusPill(text: "Loaded", tint: .blue)
    case "stale":
        SjelStatusPill(text: "Stale", tint: .orange)
    default:
        SjelStatusPill(text: "Stopped", tint: .secondary)
    }
}
