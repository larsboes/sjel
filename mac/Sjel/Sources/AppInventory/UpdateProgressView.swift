import SwiftUI
import SjelKit

/// Snapshot that `remediate.py update-all --progress-file` rewrites at every step.
struct UpdateProgress: Decodable, Equatable {
    struct Job: Decodable, Equatable, Identifiable {
        let name: String
        let path: String
        let status: String
        let step: String
        let summary: String
        /// The project's duration on its last run; nil before its first run.
        let etaSeconds: Double?
        let seconds: Double?
        let jobStarted: Double?

        var id: String { path }
        var isDone: Bool { status != "pending" && status != "running" }

        enum CodingKeys: String, CodingKey {
            case name, path, status, step, summary, seconds
            case etaSeconds = "eta_seconds"
            case jobStarted = "job_started"
        }
    }

    let started: Double
    let finished: Double?
    let jobs: [Job]

    /// Shown until the script writes its first snapshot (Homebrew upgrades run before it).
    static var starting: UpdateProgress {
        UpdateProgress(started: Date().timeIntervalSince1970, finished: nil, jobs: [])
    }

    /// Seconds left: the last duration of each pending project plus what remains of the running
    /// one. Nil when no jobs have been reported yet or any unfinished project has no recorded duration.
    func remaining(at now: Double) -> Double? {
        guard !jobs.isEmpty else { return nil }
        var total = 0.0
        for job in jobs where !job.isDone {
            guard let eta = job.etaSeconds else { return nil }
            let elapsed = job.jobStarted.map { now - $0 } ?? 0
            total += max(eta - elapsed, 5)
        }
        return total
    }
}

struct UpdateProgressView: View {
    let progress: UpdateProgress
    let resultMessage: String?

    var body: some View {
        if let finished = progress.finished {
            content(now: finished)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                content(now: context.date.timeIntervalSince1970)
            }
        }
    }

    private func content(now: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header(now: now)
            if progress.jobs.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Starting…").font(.callout).foregroundStyle(SjelText.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(progress.jobs) { job in
                            row(job, now: now)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 120, maxHeight: 320)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private func header(now: Double) -> some View {
        let done = progress.jobs.filter(\.isDone).count
        let elapsed = Self.clock(now - progress.started)
        if progress.finished != nil {
            Text(resultMessage ?? "Finished")
                .font(.subheadline.weight(.medium))
            Text("\(sjelCount(progress.jobs.count, "project")) in \(elapsed)")
                .font(.caption)
                .foregroundStyle(SjelText.secondary)
        } else {
            if progress.jobs.isEmpty {
                ProgressView()
                    .progressViewStyle(.linear)
            } else {
                ProgressView(value: Double(done), total: Double(max(progress.jobs.count, 1)))
            }
            HStack {
                Text(progress.jobs.isEmpty ? "Elapsed \(elapsed)" : "Project \(min(done + 1, progress.jobs.count)) of \(progress.jobs.count) · elapsed \(elapsed)")
                Spacer()
                if let left = progress.remaining(at: now) {
                    Text("about \(Self.clock(left)) left")
                } else if !progress.jobs.isEmpty {
                    Text("estimate after the first run")
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(SjelText.secondary)
        }
    }

    private func row(_ job: UpdateProgress.Job, now: Double) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                if job.status == "running" {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: Self.icon(job.status)).foregroundStyle(Self.tint(job.status))
                }
            }
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.name).font(.callout.weight(job.status == "running" ? .semibold : .regular))
                if job.isDone, !job.summary.isEmpty {
                    Text(job.summary)
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                        .textSelection(.enabled)
                } else if job.status == "running", !job.step.isEmpty {
                    Text(job.step.prefix(1).uppercased() + job.step.dropFirst() + "…")
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                }
            }
            Spacer()
            Text(timing(job, now: now))
                .font(.caption.monospacedDigit())
                .foregroundStyle(SjelText.secondary)
        }
    }

    private func timing(_ job: UpdateProgress.Job, now: Double) -> String {
        if let seconds = job.seconds { return Self.clock(seconds) }
        if job.status == "running", let start = job.jobStarted {
            let eta = job.etaSeconds.map { " / ~\(Self.clock($0))" } ?? ""
            return Self.clock(now - start) + eta
        }
        return job.etaSeconds.map { "~\(Self.clock($0))" } ?? ""
    }

    static func clock(_ seconds: Double) -> String {
        let s = max(Int(seconds.rounded()), 0)
        return s < 60 ? "\(s)s" : "\(s / 60):" + String(format: "%02d", s % 60)
    }

    static func icon(_ status: String) -> String {
        switch status {
        case "updated": "checkmark.circle.fill"
        case "unchanged": "equal.circle"
        case "rolled_back": "arrow.uturn.backward.circle.fill"
        case "test_failed": "exclamationmark.circle.fill"
        case "failed": "xmark.circle.fill"
        default: "circle"
        }
    }

    static func tint(_ status: String) -> Color {
        switch status {
        case "updated": .green
        case "rolled_back", "test_failed": .orange
        case "failed": .red
        default: .secondary
        }
    }
}
