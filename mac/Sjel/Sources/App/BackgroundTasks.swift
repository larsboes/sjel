import Foundation
import SjelKit
import SwiftUI

/// A long command that `shell/background` runs. Today reads its state files, as it does for the music worker.
struct BackgroundTask: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let status: String
    let pid: Int32?
    let done: Double
    let total: Double
    let unit: String
    let message: String
    let finishedAt: Double?

    static let folder = URL.applicationSupportDirectory.appending(path: "Sjel/Background")
    /// How long an ended task stays on Today, so that a job from the night is there in the morning. A failed one stays until the owner dismisses it.
    static let keepsFinished: TimeInterval = 24 * 3600

    static func load(from folder: URL = folder) -> [Self] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { file in (try? Data(contentsOf: file)).flatMap { try? MusicTool.decode(Self.self, from: $0) } }
            .sorted { $0.id < $1.id }
    }

    enum Phase: Equatable {
        case running, attention(String), complete
    }

    func phase(now: Date = .now, alive: (Int32) -> Bool = { kill($0, 0) == 0 }) -> Phase? {
        switch status {
        case "running":
            // Without a process ID the worker is still starting.
            guard let pid, !alive(pid) else { return .running }
            return .attention("Ended early. Resume it.")
        case "failed":
            return .attention(message.isEmpty ? "Ended early. Resume it." : message)
        case "stopped" where isRecent(now):
            return .attention(message.isEmpty ? "Ended early. Resume it." : message)
        case "done" where isRecent(now):
            return .complete
        default:
            return nil
        }
    }

    private func isRecent(_ now: Date) -> Bool { now.timeIntervalSince1970 - (finishedAt ?? 0) < Self.keepsFinished }

    /// Removes the state and the log. The tool refuses it while the task runs.
    func dismiss() async throws {
        let tool = SjelPaths.repoRoot.appending(path: "shell/background").path, id = id
        let result = try await Task.detached { try Subprocess.run(tool, arguments: ["forget", id]) }.value
        guard result.exitCode == 0 else {
            throw RexPane.Failure(errorDescription: "Sjel could not dismiss “\(title)”. \(result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// In a Rex pane, because the command needs the PATH of the shell.
    func resume() throws { try RexPane.open(["shell/background", "resume", id]) }

    /// Such as "12.4 of 70.1 GB". Nil until the command reports a total.
    var amount: String? {
        guard total > 0 else { return nil }
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
        return "\(done.formatted(style)) of \(total.formatted(style)) \(unit)"
    }
}

struct BackgroundTasksCard: View {
    let tasks: [BackgroundTask]

    var body: some View {
        TodayPanel("Background tasks", systemImage: "arrow.trianglehead.2.clockwise") {
            EmptyView()
        } content: {
            ForEach(tasks) { task in
                switch task.phase() {
                case .running:
                    VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                        TodayRow(task.title, detail: task.amount ?? "Running")
                        if task.total > 0 { ProgressView(value: min(task.done, task.total), total: task.total) }
                    }
                    .help(task.message.isEmpty ? task.title : task.message)
                case .attention(let reason):
                    HStack(spacing: SjelSpacing.s) {
                        TodayRow(task.title, detail: reason, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                        Button("Resume") { attempt { try task.resume() } }.help("Run the command again where it stopped")
                        Button("Dismiss") { attempt { try await task.dismiss() } }.help("Remove it from Today, with its log")
                    }
                    .buttonStyle(.sjelLink)
                case .complete:
                    TodayRow(task.title, detail: task.message.isEmpty ? "Done" : task.message,
                             systemImage: "checkmark.circle.fill", tint: .green)
                case nil:
                    EmptyView()
                }
            }
        }
        .accessibilityIdentifier("sjel.today.backgroundTasks")
    }

    /// Today reads the state files every few seconds, so a dismissed row goes by itself.
    private func attempt(_ action: @escaping @MainActor () async throws -> Void) {
        Task { do { try await action() } catch { NSApp.presentError(error) } }
    }
}
