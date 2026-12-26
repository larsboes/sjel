import Charts
import SjelKit
import SwiftUI

/// Compact Vision score histogram with a threshold slider for one-step discard flagging.
struct ScoreDistributionBar: View {
    let shots: [Shot]
    let marks: [String: ReviewMark]
    let queuedIDs: Set<String>
    @Binding var threshold: Double
    let onBulkFlag: ([String]) -> Void

    private struct ScoreBin: Identifiable {
        let low: Int
        let count: Int
        var id: Int { low }
    }

    private var scoredShots: [(shot: Shot, score: Int)] {
        shots.compactMap { shot in
            guard let score = shot.signal?.score.displayScore else { return nil }
            return (shot, score)
        }
    }

    private var bins: [ScoreBin] {
        var counts = Array(repeating: 0, count: 10)
        for item in scoredShots {
            let idx = min(9, max(0, item.score / 10))
            counts[idx] += 1
        }
        return counts.enumerated().map { ScoreBin(low: $0.offset * 10, count: $0.element) }
    }

    private var candidateIDs: [String] {
        let cutoff = Int(threshold.rounded())
        return scoredShots
            .filter { $0.score <= cutoff && marks[$0.shot.id] == nil && !queuedIDs.contains($0.shot.id) }
            .map(\.shot.id)
    }

    var body: some View {
        let candidates = candidateIDs
        let cutoff = Int(threshold.rounded())
        HStack(spacing: SjelSpacing.m) {
            Chart {
                ForEach(bins) { bin in
                    BarMark(
                        x: .value("Score", bin.low + 5),
                        y: .value("Count", bin.count),
                        width: .fixed(14)
                    )
                    .foregroundStyle(bin.low + 9 <= cutoff ? Color.orange.opacity(0.85) : Color.accentColor.opacity(0.45))
                    .cornerRadius(2)
                }
                RuleMark(x: .value("Threshold", cutoff))
                    .foregroundStyle(.orange)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
            }
            .chartXScale(domain: 0...100)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(width: 170, height: 30)

            HStack(spacing: SjelSpacing.s) {
                Text("≤ \(cutoff)")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .frame(width: 32, alignment: .trailing)
                Slider(value: $threshold, in: 10...60, step: 5)
                    .frame(width: 110)
                    .help("Vision score threshold for bulk discard flagging.")
            }

            Button("Flag \(candidates.count) ≤ \(cutoff) as Discard?") {
                onBulkFlag(candidates)
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .disabled(candidates.isEmpty)
            .help("Marks unmarked, non-queued stills at or below score \(cutoff) as Discard?. Undoable with ⌘Z; nothing is deleted.")

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: SjelRadius.inset))
    }
}
