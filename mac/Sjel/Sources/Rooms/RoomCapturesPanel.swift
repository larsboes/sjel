import AppKit
import Observation
import RoomsKit
import SjelKit
import SwiftUI

/// The room captures on this Mac and the running tool command. Training takes long, so the state is
/// shared and survives a change to another section.
@MainActor
@Observable
final class RoomCaptureModel {
    static let shared = RoomCaptureModel()

    struct Running: Equatable {
        let command: RoomCaptureTool.Command
        var fraction: Double?
        var message: String?
    }

    typealias Runner = @Sendable (RoomCaptureTool.Command, @escaping @Sendable (String) -> Void) async throws -> String

    private(set) var captures: [RoomCapture] = []
    /// Captures that only the tool knows, for example on the iPhone.
    private(set) var remote: [RoomCaptureReport.Listed] = []
    private(set) var running: Running?
    private(set) var log: [String] = []
    private(set) var results: [String: RoomCaptureReport.Result] = [:]
    private(set) var error: String?
    /// What the last pull did.
    private(set) var pullResult: RoomCaptureReport.Result?
    private(set) var refresh: RoomCaptureReport.Refresh?
    private var task: Task<Void, Never>?
    private let root: URL
    private let runner: Runner
    private static let logLimit = 200

    init(root: URL = RoomCaptureStore.defaultRoot,
         runner: @escaping Runner = { try await RoomCaptureTool.run($0, onLine: $1) }) {
        self.root = root
        self.runner = runner
    }

    func splat(flat: String, stamp: String) -> RoomSplat? {
        captures.first { $0.flat == flat && $0.stamp == stamp }?.splat
    }

    func reload() async {
        let root = root
        captures = await Task.detached(priority: .userInitiated) { RoomCaptureStore.readAll(root: root) }.value
        let local = Set(captures.map(\.id))
        remote.removeAll { local.contains($0.id) }
    }

    func start(_ command: RoomCaptureTool.Command) {
        guard running == nil else { return }
        if case .refresh = command { refresh = nil }
        running = Running(command: command)
        error = nil
        pullResult = nil
        log = []
        task = Task {
            await perform(command)
            if case .refresh = command, let refresh, !Task.isCancelled {
                let sync = RoomCaptureTool.Command.sync(flat: refresh.flat, stamp: refresh.stamp)
                running = Running(command: sync)
                await perform(sync)
            }
            running = nil
            task = nil
        }
    }

    func cancel() {
        running?.message = "Stopping…"
        task?.cancel()
    }

    /// Waits for the running command. Tests use it.
    func finish() async { await task?.value }

    private func perform(_ command: RoomCaptureTool.Command) async {
        let (lines, continuation) = AsyncStream.makeStream(of: String.self)
        let reader = Task { for await line in lines { receive(line, command: command) } }
        var output: String?
        do {
            output = try await runner(command) { continuation.yield($0) }
        } catch is CancellationError {
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        continuation.finish()
        await reader.value
        switch command {
        case .sync:
            if output != nil { refresh?.synced = true }
            return
        case .list:
            if let output {
                if let listed = RoomCaptureReport.listed(in: output) {
                    remote = listed
                } else {
                    error = "The capture tool printed a list that Sjel cannot read."
                }
            }
        case .check(let flat, let stamp), .train(let flat, let stamp):
            if let output { results["\(flat)/\(stamp)"] = RoomCaptureReport.result(in: output) }
        case .pull:
            if let output { pullResult = RoomCaptureReport.result(in: output) }
        case .refresh: break
        }
        // Filter the new list against local captures before trusting a refreshed splat.
        await reload()
        if case .refresh(let flat) = command, let output {
            guard let updated = RoomCaptureReport.refresh(in: output, flat: flat),
                  splat(flat: flat, stamp: updated.stamp) != nil else {
                error = "Could not verify the apartment view on this Mac. Check the tool output before syncing."
                return
            }
            refresh = updated
        }
    }

    private func receive(_ line: String, command: RoomCaptureTool.Command) {
        log.append(line)
        if log.count > Self.logLimit { log.removeFirst(log.count - Self.logLimit) }
        guard command != .list, !Task.isCancelled else { return }
        if case .sync = command { return }
        let progress = RoomCaptureReport.progress(of: line)
        if let fraction = progress.fraction { running?.fraction = fraction }
        if let message = progress.message { running?.message = message }
    }
}

struct RefreshApartmentButton: View {
    let action: () -> Void

    var body: some View {
        Button("Refresh Apartment", systemImage: "arrow.triangle.2.circlepath", action: action)
            .buttonStyle(.glassProminent)
            .accessibilityIdentifier("sjel.rooms.refreshApartment")
            .help("Pull this apartment from iPhone, update the local view and sync the plan and splat to Sjel Web.")
    }
}

struct RoomCapturesPanel: View {
    @Bindable var model: RoomCaptureModel
    let flat: String
    let stamp: String
    let show: (String) -> Void
    private var current: String { "\(flat)/\(stamp)" }
    @State private var showsLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            RefreshApartmentButton { model.start(.refresh(flat: flat)) }
                .disabled(model.running != nil)
            Text("Save a scan of \(flat) with Photos on. Connect and unlock your iPhone. Only the plan and compressed splat sync to Sjel Web.")
                .font(.caption)
                .foregroundStyle(SjelText.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let running = model.running { progress(running) }
            if let updated = model.refresh, updated.flat == flat {
                outcome(updated.result)
                Label(updated.synced ? "Synced to Sjel Web" : "Saved on Mac",
                      systemImage: updated.synced ? "checkmark.circle" : "internaldrive")
                    .font(.callout)
                HStack {
                    if updated.stamp != stamp {
                        Button("Show Scan") { show(updated.stamp) }
                    }
                    if !updated.synced && model.running == nil {
                        Button("Retry Sync") { model.start(.sync(flat: flat, stamp: updated.stamp)) }
                    }
                }
                .controlSize(.small)
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
            Divider()
            HStack {
                Text("All captures")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button { model.start(.list) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .help("Read the captures again")
                    .accessibilityLabel("Refresh room captures")
                Button("Pull from iPhone") { model.start(.pull) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .accessibilityIdentifier("sjel.rooms.captures.pull")
            }
            .disabled(model.running != nil)

            if let pullResult = model.pullResult {
                outcome(pullResult)
            }

            if model.captures.isEmpty && model.remote.isEmpty {
                Text("No captures yet. Record a room with Sjel on the iPhone, then pull it.")
                    .font(.callout)
                    .foregroundStyle(SjelText.secondary)
            }
            ForEach(ordered) { row($0) }
            ForEach(model.remote) { capture in
                captureLabel(capture.id, state: capture.problem ?? capture.state)
            }

            if !model.log.isEmpty {
                DisclosureGroup("Tool output", isExpanded: $showsLog) {
                    ScrollView {
                        Text(model.log.joined(separator: "\n"))
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .defaultScrollAnchor(.bottom)
                    .frame(height: 160)
                }
                .font(.caption)
            }
        }
        .padding(SjelSpacing.m)
        .sjelCardSurface()
    }

    private var ordered: [RoomCapture] {
        model.captures.filter { $0.id == current } + model.captures.filter { $0.id != current }
    }

    private func progress(_ running: RoomCaptureModel.Running) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            HStack {
                Text(title(running.command)).font(.callout.weight(.medium))
                Spacer()
                Button("Cancel") { model.cancel() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
            if let fraction = running.fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            if let message = running.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(SjelText.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func title(_ command: RoomCaptureTool.Command) -> String {
        switch command {
        case .list: "Reading captures…"
        case .pull: "Pulling from the iPhone…"
        case .refresh(let flat): "Refreshing \(flat)…"
        case .sync: "Syncing to Sjel Web…"
        case .train(_, let stamp): "Training \(stamp)…"
        case .check(_, let stamp): "Checking \(stamp)…"
        }
    }

    private func row(_ capture: RoomCapture) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            captureLabel(capture.id, state: capture.state)
            if let frames = capture.frameCount {
                Text("\(frames.formatted()) photos\(capture.hasDepth ? " · LiDAR points" : "")")
                    .font(.caption)
                    .foregroundStyle(SjelText.secondary)
            }
            if let result = model.results[capture.id] {
                outcome(result)
            }
            HStack(spacing: SjelSpacing.s) {
                Button(capture.splat == nil ? "Train" : "Train Again") {
                    model.start(.train(flat: capture.flat, stamp: capture.stamp))
                }
                .disabled(capture.frameCount == nil)
                Button("Check") { model.start(.check(flat: capture.flat, stamp: capture.stamp)) }
                Button { NSWorkspace.shared.activateFileViewerSelecting([capture.folder]) } label: { Image(systemName: "folder") }
                    .help("Show the capture in Finder")
                    .accessibilityLabel("Show the capture in Finder")
            }
            .buttonStyle(.glass)
            .controlSize(.mini)
            .disabled(model.running != nil)
        }
        .padding(SjelSpacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(capture.id == current ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.03),
                    in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
    }

    private func outcome(_ result: RoomCaptureReport.Result) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            if let summary = result.summary { Text(summary).foregroundStyle(SjelText.secondary) }
            ForEach(result.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        .font(.caption)
        .textSelection(.enabled)
    }

    private func captureLabel(_ name: String, state: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.callout.weight(.medium)).lineLimit(1)
            Text(state).font(.caption).foregroundStyle(SjelText.secondary)
        }
    }
}

/// The linked objects of a scan and their item models.
struct OwnItemsCard: View {
    let entries: [OwnItemEntry]
    @Binding var isShown: Bool
    let rotate: (OwnItemPlacement) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            HStack {
                Label("My items", systemImage: "cube.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Toggle("Show in 3D", isOn: $isShown)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.callout)
                    .accessibilityIdentifier("sjel.rooms.ownItemsToggle")
            }
            if entries.isEmpty {
                Text("Link furniture below to an item. Its 3D scan then appears in the room.")
                    .font(.callout)
                    .foregroundStyle(SjelText.secondary)
            }
            ForEach(entries) { entry in
                HStack(spacing: SjelSpacing.s) {
                    Text(entry.name).font(.callout).lineLimit(1)
                    Spacer()
                    switch entry.state {
                    case .placed(let placement):
                        Button { rotate(placement) } label: {
                            Label("Rotate 90°", systemImage: "rotate.right").font(.caption)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.mini)
                        .disabled(!isShown)
                        .accessibilityLabel("Rotate \(entry.name) by 90 degrees")
                    case .noModel:
                        Text("No 3D scan yet").font(.caption).foregroundStyle(.orange)
                    case .noPosition:
                        Text("No position in this scan").font(.caption).foregroundStyle(SjelText.secondary)
                    }
                }
            }
        }
        .padding(SjelSpacing.m)
        .sjelCardSurface()
    }
}
