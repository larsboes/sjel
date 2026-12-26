import SjelKit
import Foundation
import Observation
import SwiftUI

/// Live state of `music queue`. The CLI owns the queue: this view only reads its status and sends
/// requests, so a button press here and a terminal command share one queue and one worker.
struct SpotifyQueueStatus: Decodable, Sendable {
    struct Pending: Decodable, Sendable {
        let title: String
        let fileVerified: Bool
    }

    struct Result: Decodable, Sendable, Identifiable {
        let artist: String
        let title: String
        let status: String
        let reason: String?
        let playlists: String?
        let at: String?
        var id: String { "\(at ?? "")|\(artist)|\(title)" }
    }

    let status: String
    let requested: Int
    let current: String?
    let message: String
    let imported: Int
    let total: Int
    let queueName: String
    let queueNames: [String]
    let canSwitch: Bool
    let nextCount: Int
    let noSourceCount: Int
    let reviewCount: Int?
    let pending: Pending?
    let importedToday: Int
    let dailyLimit: Int
    let workerRunning: Bool
    let recent: [Result]
}

enum SpotifyQueueTool {
    static func run(_ arguments: [String]) async throws -> SpotifyQueueStatus {
        try MusicTool.decode(SpotifyQueueStatus.self, from: try await MusicTool.run(["queue"] + arguments))
    }
}

@MainActor @Observable final class SpotifyQueueJob {
    private(set) var status: SpotifyQueueStatus?
    private(set) var error: String?
    private(set) var sending = false

    private var revision = 0

    func refresh() async {
        guard !sending else { return }
        await send(["status"], marksSending: false)
    }

    func select(_ name: String) async { await send(["select", "--name", name]) }
    func start(_ name: String) async { await send(["next", "--name", name]) }
    func stop() async { await send(["stop"]) }
    func resume() async { await send(["resume"]) }

    private func send(_ arguments: [String], marksSending: Bool = true) async {
        guard !sending else { return }
        revision += 1
        let request = revision
        sending = marksSending
        defer { if marksSending { sending = false } }
        do {
            let result = try await SpotifyQueueTool.run(arguments)
            guard request == revision else { return }
            status = result
            error = nil
        } catch {
            if request == revision { self.error = error.localizedDescription }
        }
    }
}

struct SpotifyQueueSections: View {
    @Environment(\.scenePhase) private var scenePhase
    let job: SpotifyQueueJob

    var body: some View {
        Section {
            if let status = job.status {
                if status.queueNames.count > 1 {
                    Picker("Queue", selection: Binding(
                        get: { status.queueName },
                        set: { name in Task { await job.select(name) } }
                    )) {
                        ForEach(status.queueNames, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(job.sending || !status.canSwitch)
                }
                summary(status)
                controls(status)
            } else if job.error == nil {
                ProgressView().controlSize(.small)
            }
            if let error = job.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
        } header: { Text("Spotify queue") }

        if let recent = job.status?.recent, !recent.isEmpty {
            Section {
                ForEach(recent.prefix(8)) { result in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: icon(result.status)).foregroundStyle(color(result.status))
                        VStack(alignment: .leading) {
                            Text("\(result.artist) – \(result.title)")
                            if let detail = result.status == "verified" ? result.playlists : result.reason {
                                Text(detail).font(.callout).foregroundStyle(SjelText.secondary).lineLimit(2)
                            }
                        }
                    }
                }
            } header: { Text("Recent") }
        }

        Section {
            Text("Downloads use no Google account and no browser cookies. YouTube sees the public IP "
                 + "address of this Mac or of the VPN server. Only download media you're allowed to.")
                .font(.callout).foregroundStyle(SjelText.secondary)
        }
        .task(id: scenePhase) {
            await job.refresh()
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(job.status?.workerRunning == true ? 3 : 10)) }
                catch { return }
                await job.refresh()
            }
        }
    }

    @ViewBuilder private func controls(_ status: SpotifyQueueStatus) -> some View {
        HStack {
            if status.canSwitch {
                if status.nextCount > 0 {
                    Button("Start next batch · up to \(status.nextCount)", systemImage: "arrow.down.circle") {
                        Task { await job.start(status.queueName) }
                    }
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("sjel.music.nextBatch")
                } else if status.importedToday >= status.dailyLimit {
                    Label("Daily limit reached. Start another batch tomorrow.", systemImage: "calendar")
                } else {
                    Text("No more songs ready in this queue.")
                }
            } else {
                if !status.workerRunning && (status.pending != nil || status.status != "done") {
                    Button("Resume", systemImage: "play.circle") { Task { await job.resume() } }
                        .buttonStyle(.glassProminent)
                }
                if status.requested > 0 {
                    Button("Stop", systemImage: "stop.circle") { Task { await job.stop() } }
                        .help("Clear the remaining request after the current song")
                }
            }
            if job.sending { ProgressView().controlSize(.small) }
        }
        .disabled(job.sending)
        if status.canSwitch && status.nextCount > 0 {
            Text("Connect Proton VPN and open Music before starting. Both queues share the daily limit.")
                .font(.callout).foregroundStyle(SjelText.secondary)
        }
    }

    @ViewBuilder private func summary(_ status: SpotifyQueueStatus) -> some View {
        ProgressView(value: Double(status.imported), total: Double(max(status.total, 1))) {
            Text("\(status.imported) of \(status.total) local files verified")
        } currentValueLabel: {
            Text("Completed today: \(status.importedToday) of \(status.dailyLimit) · \(status.noSourceCount) with no source")
        }
        if let count = status.reviewCount, count > 0 {
            Text("\(count) need source review").foregroundStyle(SjelText.secondary)
        }
        if let pending = status.pending {
            Text(pending.fileVerified
                 ? "\(pending.title): file verified, playlist completion pending"
                 : "\(pending.title): awaiting file verification")
                .foregroundStyle(SjelText.secondary)
        }
        switch status.status {
        case "running", "starting":
            let idleLabel = status.status == "starting" ? "Starting…" : "Waiting for the next track…"
            Label(status.current.map { "Importing \($0)" } ?? idleLabel, systemImage: "arrow.down.circle.dotted")
            Text("\(status.requested) left in this batch").foregroundStyle(SjelText.secondary)
        case "blocked", "daily_limit", "interrupted":
            Label(status.message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        default:
            Label(status.message.isEmpty ? "Idle" : status.message, systemImage: "checkmark.circle")
                .foregroundStyle(SjelText.secondary)
        }
    }

    private func icon(_ status: String) -> String {
        switch status {
        case "verified": "checkmark.circle.fill"
        case "no_source", "review_edition": "questionmark.circle"
        default: "xmark.circle"
        }
    }

    private func color(_ status: String) -> Color {
        switch status {
        case "verified": .green
        case "no_source", "review_edition": .secondary
        default: .orange
        }
    }
}
