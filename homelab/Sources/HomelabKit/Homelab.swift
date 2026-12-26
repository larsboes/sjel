import Foundation
import Observation
import SjelKit
import SwiftUI

/// One homelab node that publishes its status for Sjel. The node side is the `status-page` role in
/// the private `homelab` repository (`modules/status-page.nix`); its `docs/operations.md`
/// section "Status and discovery" describes the endpoints. Sjel finds the nodes in the `nodes.json` of `HomelabConfig.node`, the seed, built from `nodes.toml`.
public struct HomelabNode: Hashable, Sendable, Identifiable, Codable {
    public let name: String
    /// Served by `tailscale serve`, so it answers on the tailnet only, with a valid certificate.
    public let statusURL: URL
    /// The node's push endpoint, when it sends alert notifications to Sjel (`HomelabPush`).
    public var pushURL: URL?
    /// The owner turns this machine on only when it is needed, so no answer is not a fault.
    /// Optional, because a saved list from an older version has no such field.
    public var onDemand: Bool?
    public var id: String { name }

    public init(name: String, statusURL: URL, pushURL: URL? = nil, onDemand: Bool? = nil) {
        self.name = name
        self.onDemand = onDemand
        self.statusURL = statusURL
        self.pushURL = pushURL
    }

    /// The node list next to the status file on the same host.
    public var directoryURL: URL { statusURL.deletingLastPathComponent().appending(path: "nodes.json") }
}

/// A node's `nodes.json`, schema 1: every node with role `status-page`.
public struct NodeDirectory: Decodable, Sendable {
    public struct Entry: Decodable, Sendable {
        public var name: String
        public var description: String?
        public var statusUrl: URL
        public var pushUrl: URL?
        public var onDemand: Bool?
    }

    public var schema: Int
    public var nodes: [Entry]

    public static func nodes(from data: Data) throws -> [HomelabNode] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(NodeDirectory.self, from: data).nodes.map {
            HomelabNode(name: $0.name, statusURL: $0.statusUrl, pushURL: $0.pushUrl, onDemand: $0.onDemand)
        }
    }
}

/// The node's `status.json`, schema 1. Every sensor field is optional: a node without a battery
/// or without the SMC power key leaves it out.
public struct NodeStatus: Decodable, Sendable, Equatable {
    public struct Battery: Decodable, Sendable, Equatable {
        public var charge: Int?
        public var status: String?
        public var ac: Bool?
        public var tempC: Int?
    }

    public struct CPU: Decodable, Sendable, Equatable {
        public var tempC: Int?
        public var packageWatts: Double?
        /// All cores together, averaged since the node's previous sample.
        public var usePercent: Int?
        public var load1: Double?
        public var powerLimitWatts: Double?
    }

    public struct GPU: Decodable, Sendable, Equatable {
        public var watts: Double?
        public var mhz: Int?
        public var maxMhz: Int?
    }

    /// Memory or disk, in MB.
    public struct Usage: Decodable, Sendable, Equatable {
        public var usedMb: Int
        public var totalMb: Int
        public var fraction: Double { totalMb > 0 ? Double(usedMb) / Double(totalMb) : 0 }
    }

    public struct Service: Decodable, Sendable, Equatable, Identifiable {
        public var name: String
        public var state: String
        public var id: String { name }
        public var isActive: Bool { state == "active" }
    }

    public struct Alert: Decodable, Sendable, Equatable, Hashable {
        public enum Level: String, Decodable, Sendable, Comparable {
            case warning, critical
            public static func < (a: Self, b: Self) -> Bool { a == .warning && b == .critical }
        }
        public var level: Level
        public var text: String

        public init(level: Level, text: String) {
            self.level = level
            self.text = text
        }
    }

    public var schema: Int
    public var node: String
    public var description: String?
    public var generated: Date
    public var uptimeS: Int?
    public var battery: Battery?
    public var cpu: CPU?
    public var gpu: GPU?
    public var memory: Usage?
    public var disk: Usage?
    public var systemWatts: Double?
    public var services: [Service]
    public var failedUnits: [String]
    public var alerts: [Alert]

    public static func decode(_ data: Data) throws -> NodeStatus {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(NodeStatus.self, from: data)
    }
}

/// What Sjel knows about one node after a load.
public struct NodeReport: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable {
        case loaded(NodeStatus)
        case unreachable(String)
        /// An on-demand node does not answer. Off and hung look the same from here.
        case off
    }

    /// The node writes its status every 5 minutes. An older file means its timer stopped.
    public static let staleAfter: TimeInterval = 15 * 60

    public let node: HomelabNode
    public let state: State
    public let checkedAt: Date
    public var id: String { node.id }

    public init(node: HomelabNode, state: State, checkedAt: Date) {
        self.node = node
        self.state = state
        self.checkedAt = checkedAt
    }

    public var status: NodeStatus? {
        if case .loaded(let status) = state { status } else { nil }
    }

    /// The node's own alerts, plus what only the client can see: no answer, or an old file.
    public var alerts: [NodeStatus.Alert] {
        switch state {
        case .off: return []
        case .unreachable(let reason):
            return [NodeStatus.Alert(level: .critical, text: "Not reachable: \(reason)")]
        case .loaded(let status):
            var alerts = status.alerts
            if checkedAt.timeIntervalSince(status.generated) > Self.staleAfter {
                let age = RelativeDateTimeFormatter().localizedString(for: status.generated, relativeTo: checkedAt)
                alerts.insert(NodeStatus.Alert(level: .warning, text: "Status last written \(age)."), at: 0)
            }
            return alerts
        }
    }

    public var worstLevel: NodeStatus.Alert.Level? { alerts.map(\.level).max() }
}

/// Loads the nodes' status when a view asks for it. Sjel does not poll in the background:
/// Homelab loads when it opens, Today loads when it appears and the last load is old.
@MainActor @Observable
public final class HomelabStore {
    public static let shared = HomelabFixture.isActive
        ? HomelabStore(defaults: HomelabFixture.defaults)
        : HomelabStore()

    /// Today reloads only when the last load is older than this.
    public static let todayMaxAge: TimeInterval = 5 * 60
    /// The open Homelab view reloads this often. The node writes a new sample every 3 minutes.
    public static let openRefreshInterval: Duration = .seconds(60)
    public nonisolated static let requestTimeout: TimeInterval = 8

    public private(set) var reports: [NodeReport] = []
    private(set) var mac: MacHealth?
    private(set) var checkingMac = false
    private(set) var checkedMac = false

    // The laptop can sleep. Only the open view asks for it, never Today or node discovery.
    func refreshMac() async {
        guard !checkingMac else { return }
        checkingMac = true
        defer { checkingMac = false; checkedMac = true }
        guard let macURL else { return }
        mac = try? await MacHealth.decode(fetch(macURL))
    }

    public func refreshView() async {
        async let laptop: Void = refreshMac()
        await refresh()
        await laptop
    }
    public private(set) var loadedAt: Date?
    public private(set) var isLoading = false

    /// The last node list from `nodes.json`, so a node that is down still shows as unreachable.
    static let cacheKey = "homelab.nodes"

    /// Nil when `HomelabConfig` names no node.
    let seed: HomelabNode?
    let macURL: URL?
    private let defaults: UserDefaults
    private let fetch: @Sendable (URL) async throws -> Data

    public init(seed: HomelabNode? = HomelabConfig.current.node,
                macURL: URL? = MacHealth.endpoint,
                defaults: UserDefaults = .standard,
                fetch: (@Sendable (URL) async throws -> Data)? = nil) {
        self.seed = seed
        self.macURL = macURL
        self.defaults = defaults
        self.fetch = fetch ?? { url in
            var request = URLRequest(url: url, timeoutInterval: HomelabStore.requestTimeout)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await HomelabHTTP.session(request)
            if response.statusCode != 200 { throw URLError(.badServerResponse) }
            return data
        }
    }

    public func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let fetch = self.fetch
        let nodes = await discoverNodes()
        let reports = await withTaskGroup(of: NodeReport.self) { group in
            for node in nodes {
                group.addTask {
                    var state: NodeReport.State
                    do {
                        state = .loaded(try NodeStatus.decode(try await fetch(node.statusURL)))
                    } catch let error as URLError {
                        state = .unreachable(Self.describe(error))
                    } catch {
                        state = .unreachable("The status file is not valid.")
                    }
                    if case .unreachable = state, node.onDemand == true { state = .off }
                    return NodeReport(node: node, state: state, checkedAt: .now)
                }
            }
            var all: [NodeReport] = []
            for await report in group { all.append(report) }
            return all
        }
        let order = nodes.map(\.name)
        self.reports = reports.sorted { (order.firstIndex(of: $0.node.name) ?? 0) < (order.firstIndex(of: $1.node.name) ?? 0) }
        loadedAt = .now
    }

    /// The seed's `nodes.json`, else the last list that loaded, else the seed alone.
    /// Empty without a seed.
    func discoverNodes() async -> [HomelabNode] {
        guard let seed else { return [] }
        if let data = try? await fetch(seed.directoryURL),
           let nodes = try? NodeDirectory.nodes(from: data), !nodes.isEmpty {
            defaults.set(try? JSONEncoder().encode(nodes), forKey: Self.cacheKey)
            return nodes
        }
        if let data = defaults.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode([HomelabNode].self, from: data), !cached.isEmpty {
            return cached
        }
        return [seed]
    }

    public func refreshIfOld(maxAge: TimeInterval = HomelabStore.todayMaxAge) async {
        if let loadedAt, Date.now.timeIntervalSince(loadedAt) < maxAge { return }
        await refresh()
    }

    /// The Today input: nil until the first load, and nil when no node needs you.
    public var attention: HomelabAttention? {
        HomelabAttention(reports: reports)
    }

    nonisolated static func describe(_ error: URLError) -> String {
        switch error.code {
        case .timedOut, .cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed:
            "no answer. Is Tailscale on, and the node running?"
        case .notConnectedToInternet: "this device is offline."
        case .badServerResponse: "the node answered without a status file."
        default: error.localizedDescription
        }
    }
}

/// The nodes that need you, for Today. Each app passes it on as `MomentContext.Homelab`.
public struct HomelabAttention: Sendable, Equatable {
    public var nodesNeedingYou: Int
    public var headline: String
    /// A node is offline, on battery or too hot.
    public var critical: Bool

    /// Nil when every node is fine.
    public init?(reports: [NodeReport]) {
        let needing = reports.filter { !$0.alerts.isEmpty }
        guard let first = needing.first else { return nil }
        let firstAlert = first.alerts.max { $0.level < $1.level }?.text ?? ""
        nodesNeedingYou = needing.count
        headline = needing.count == 1 ? "\(first.node.name): \(firstAlert)" : "\(needing.count) homelab nodes need you"
        critical = needing.contains { $0.worstLevel == .critical }
    }
}

// MARK: - View

/// The Homelab page of the Mac: the jobs and the machines together, and Minecraft beside them.
public struct HomelabView<Jobs: View>: View {
    private enum Section: String, CaseIterable { case overview = "Overview", minecraft = "Minecraft" }

    @State private var section = Section.overview
    private let jobs: Jobs
    private let refreshJobs: @MainActor () async -> Void

    /// Another package draws the jobs of the queue.
    public init(refreshJobs: @escaping @MainActor () async -> Void, @ViewBuilder jobs: () -> Jobs) {
        (self.refreshJobs, self.jobs) = (refreshJobs, jobs())
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SjelSpacing.l) {
                Picker("Section", selection: $section) {
                    ForEach(Section.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                switch section {
                case .overview:
                    jobs
                    HomelabMachines()
                case .minecraft: MinecraftView(store: .shared)
                }
            }
            .padding(SjelSpacing.l)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .toolbar {
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .disabled(HomelabStore.shared.isLoading || HomelabStore.shared.checkingMac || MinecraftStore.shared.busy)
                    .accessibilityIdentifier("sjel.homelab.refresh")
            }
        }
        .accessibilityIdentifier("sjel.homelab")
    }

    private func refresh() async {
        switch section {
        case .overview:
            async let jobs: Void = refreshJobs()
            await HomelabStore.shared.refreshView()
            await jobs
        case .minecraft: await MinecraftStore.shared.refresh()
        }
    }
}

/// Minecraft as its own page on the iPhone.
public struct HomelabMinecraftPage: View {
    public init() {}

    public var body: some View {
        ScrollView { MinecraftView(store: .shared).padding(SjelSpacing.l) }
            .refreshable { await MinecraftStore.shared.refresh() }
    }
}

/// The machines in one group. Each opens in place. It loads again while it is on the screen.
public struct HomelabMachines: View {
    private let store = HomelabStore.shared
    /// The machine that shows its details.
    @State private var open: String?

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            if store.seed == nil {
                ContentUnavailableView("Homelab is not set up", systemImage: "server.rack",
                                       description: Text("No node is configured. \(HomelabConfig.setupHint)"))
            } else if store.loadedAt == nil {
                ProgressView("Asking the machines…").frame(maxWidth: .infinity).padding(.top, SjelSpacing.xl)
            }
            if !store.reports.isEmpty || store.macURL != nil { MachinesGroup(store: store, open: $open) }
            if let loadedAt = store.loadedAt {
                Text("Checked \(loadedAt, format: .relative(presentation: .named))")
                    .font(.footnote).foregroundStyle(SjelText.secondary).padding(.horizontal, SjelSpacing.xs)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            while !Task.isCancelled {
                await store.refreshView()
                try? await Task.sleep(for: HomelabStore.openRefreshInterval)
            }
        }
    }
}

/// The nodes and the MacBook.
struct MachinesGroup: View {
    let store: HomelabStore
    @Binding var open: String?

    var body: some View {
        SjelGroup("Machines") {
            ForEach(store.reports) { report in
                MachineRow(name: report.node.name, symbol: report.symbol, tint: report.tint, summary: report.summary, open: $open) { NodeDetails(report: report) }
            }
            if store.macURL != nil {
                MachineRow(name: "MacBook", symbol: "laptopcomputer", tint: store.mac == nil ? .secondary : store.mac?.warningTint ?? .accentColor,
                           summary: store.mac?.summary ?? (store.checkedMac ? "Asleep or offline" : "Checking…"), open: $open) { MacDetails(health: store.mac) }
            }
        }
    }
}

extension NodeReport {
    var symbol: String {
        switch (state, worstLevel) {
        case (.off, _): "power"
        case (_, nil): "server.rack"
        case (_, .critical): "exclamationmark.octagon.fill"
        case (_, .warning): "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch worstLevel {
        case .critical: .red
        case .warning: .orange
        case nil: state == .off ? .secondary : .accentColor
        }
    }

    /// One line: what is wrong first, else that all is fine.
    var summary: String {
        if state == .off { return "Off" }
        if let worst = alerts.max(by: { $0.level < $1.level }) {
            return alerts.count == 1 ? worst.text : "\(worst.text) \(alerts.count - 1) more."
        }
        return (["All fine"] + [status?.cpu?.tempC.map { "\($0) °C" }].compactMap(\.self)).joined(separator: " · ")
    }
}

/// One machine: its name and state. Open, it shows its details in place, one machine at a time.
private struct MachineRow<Details: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let name: String
    let symbol: String
    let tint: Color
    let summary: String
    @Binding var open: String?
    @ViewBuilder let details: Details

    var body: some View {
        let isOpen = open == name
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            Button { withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.35)) { open = isOpen ? nil : name } } label: {
                HStack {
                    SjelGroupLine(name, detail: summary, systemImage: symbol, tint: tint)
                    SjelFold(isOpen: isOpen)
                }
                .contentShape(.rect)
            }
            .buttonStyle(SjelPress())
            .accessibilityElement(children: .combine)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .accessibilityIdentifier("sjel.machine.\(name)")
            if isOpen { details.padding(.bottom, SjelSpacing.s).transition(.opacity) }
        }
    }
}

private struct NodeDetails: View {
    let report: NodeReport

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            // The closed row already says a single alert.
            if report.alerts.count > 1 {
                ForEach(report.alerts, id: \.self) { alert in
                    Label { Text(alert.text) } icon: {
                        Image(systemName: alert.level == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(alert.level == .critical ? Color.red : .orange)
                    }
                }
            }
            if let status = report.status {
                MachineFigures(figures: status.figures)
                let stopped = status.services.filter { !$0.isActive }, running = status.services.count - stopped.count
                ForEach(stopped) { service in
                    Label { Text("\(service.name) is \(service.state)") } icon: { Image(systemName: "circle.dashed").foregroundStyle(SjelText.secondary) }
                }
                Text(([running > 0 ? "\(sjelCount(running, "service")) running" : nil, "written \(status.generated.formatted(.relative(presentation: .named)))"] as [String?])
                    .compactMap(\.self).joined(separator: ", "))
                    .font(.footnote).foregroundStyle(SjelText.secondary)
            } else if report.state == .off {
                Text("Turned on only when it is needed.").foregroundStyle(SjelText.secondary)
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The figures of a machine. One without a value stays out.
struct MachineFigures: View {
    let figures: [(title: String, value: String)]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .topLeading)], alignment: .leading, spacing: SjelSpacing.m) {
            ForEach(figures, id: \.title) { figure in
                VStack(alignment: .leading, spacing: 1) {
                    Text(figure.title).font(.footnote).foregroundStyle(SjelText.secondary)
                    Text(figure.value).font(.body.monospacedDigit().weight(.medium))
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

extension NodeStatus {
    var figures: [(title: String, value: String)] {
        let power = systemWatts ?? cpu?.packageWatts
        let all: [(String, String?)] = [
            ("Processor", cpu?.usePercent.map { "\($0) %" }),
            ("Temperature", cpu?.tempC.map { "\($0) °C" }),
            ("Memory", memory.map(Self.usage)),
            ("Disk", disk.map(Self.usage)),
            (systemWatts == nil ? "Processor power" : "Power", power.map { "\($0.formatted(.number.precision(.fractionLength(1)))) W" }),
            ("Graphics", gpu?.watts.map { "\($0.formatted(.number.precision(.fractionLength(1)))) W" }),
            ("Battery", battery?.charge.map { "\($0) %" + (battery?.ac == true ? "" : ", not plugged in") }),
            ("On for", uptimeS.map(Self.uptime)),
        ]
        return all.compactMap { title, value in value.map { (title, $0) } }
    }

    private static func usage(_ usage: Usage) -> String {
        "\(Int((usage.fraction * 100).rounded())) % of \((Int64(usage.totalMb) * 1_048_576).formatted(.byteCount(style: .memory)))"
    }

    static func uptime(_ seconds: Int) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 86_400 ? [.day, .hour] : [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: TimeInterval(seconds)) ?? "\(seconds) s"
    }
}

/// A tile of the Homelab page. Colour stays on the icons inside.
struct NodeCardSurface<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) { content }
            .padding(SjelSpacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sjelTileSurface()
    }
}
