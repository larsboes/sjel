import Foundation
import SjelKit
import SwiftUI

/// Today reads the worker's atomic state file. Running the CLI here would start Python on every refresh.
struct MusicBatch: Decodable, Equatable, Sendable {
    let batchTotal: Int
    let batchPlaylist: String?
    let requested: Int
    let current: String?
    let message: String
    let status: String
    let pid: Int32?

    static let stateFile = URL.applicationSupportDirectory.appending(path: "Sjel/Music/queue/state.json")

    static func load() -> Self? {
        guard let data = try? Data(contentsOf: stateFile) else { return nil }
        return try? MusicTool.decode(Self.self, from: data)
    }

    enum Phase: Equatable {
        case running, attention(String), complete
    }

    var imported: Int { batchTotal - requested }

    func phase(observedRun: Bool, alive: (Int32) -> Bool = { kill($0, 0) == 0 }) -> Phase? {
        guard batchTotal > 0, (0...batchTotal).contains(requested) else { return nil }
        switch status {
        case "running", "starting":
            guard let pid, pid > 0, alive(pid) else { return .attention("Worker stopped. Check the queue.") }
            return .running
        case "blocked", "daily_limit", "interrupted", "done":
            return .attention(message.isEmpty ? "Check the queue." : message)
        case "idle" where requested == 0 && observedRun:
            return .complete
        default:
            return nil
        }
    }
}

struct MusicBatchBanner: View {
    let batch: MusicBatch
    let phase: MusicBatch.Phase
    let openQueue: () -> Void

    var body: some View {
        TodayPanel(batch.batchPlaylist ?? "Music import", systemImage: "music.note.list", open: openQueue) {
            Text("\(batch.imported) of \(batch.batchTotal)").font(.callout.monospacedDigit()).foregroundStyle(SjelText.secondary)
        } content: {
            switch phase {
            case .running:
                ProgressView(value: Double(batch.imported), total: Double(batch.batchTotal))
                    .help(batch.current ?? (batch.requested == 0 ? "Finishing batch…" : "Waiting for the next track…"))
            case .attention(let reason):
                TodayRow(reason, systemImage: "exclamationmark.triangle.fill", tint: .orange)
            case .complete:
                TodayRow("Batch complete", systemImage: "checkmark.circle.fill", tint: .green)
            }
        }
        .help("Open Spotify Queue")
        .accessibilityIdentifier("sjel.today.musicBatch")
    }
}
