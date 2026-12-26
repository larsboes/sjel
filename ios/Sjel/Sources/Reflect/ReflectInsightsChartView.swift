import Charts
import SjelKit
import SwiftUI

/// Native Swift Charts & on-device FoundationModels reflection view for the Reflect Insights tab.
struct ReflectInsightsChartView: View {
    @Environment(Vault.self) var vault
    var store: ReflectStore
    @Binding var digestBanner: String?

    @State private var aiSummary: String?
    @State private var loadingSummary = false

    private struct TrendPoint: Identifiable {
        let id: String
        let date: Date
        let score: Int
        let color: Color
    }

    private var trendPoints: [TrendPoint] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? .distantPast
        return store.entries
            .filter { $0.date >= cutoff }
            .sorted { $0.date < $1.date }
            .map { TrendPoint(id: $0.id, date: $0.date, score: $0.mood.score, color: $0.mood.accentColor.adaptive) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if store.entries.isEmpty {
                Text("Log a few check-ins to surface your mood trend, triggers, and top emotions.")
                    .font(.caption)
                    .foregroundStyle(SjelText.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .sjelCardSurface()
            } else {
                if trendPoints.count >= 2 {
                    moodTrendCard
                }

                if OnDeviceIntelligence.isAvailable && store.entries.count >= 3 {
                    onDeviceSummaryCard
                }

                if !store.topTriggers.isEmpty {
                    triggersChartCard
                }

                insightCard(
                    title: "What makes you feel Good",
                    items: store.positiveTriggers
                )
                insightCard(
                    title: "Your Top Emotions",
                    items: store.topEmotions
                )

                Button {
                    Task {
                        if let path = await store.exportWeeklyDigest(vault: vault) {
                            digestBanner = "Saved to \(path)"
                        }
                    }
                } label: {
                    HStack {
                        Label("Save Weekly Digest to Vault", systemImage: "doc.text.fill")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(.primary)
                    .padding(SjelSpacing.l)
                    .sjelCardSurface()
                }
                .buttonStyle(.plain)

                if let digestBanner {
                    Text(digestBanner)
                        .font(.caption)
                        .foregroundStyle(Color(red: 0.48, green: 0.86, blue: 0.82).adaptive)
                }
            }
        }
    }

    private var moodTrendCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("14-Day Mood Trend")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Chart(trendPoints) { point in
                AreaMark(
                    x: .value("Date", point.date),
                    y: .value("Mood", point.score)
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(
                    LinearGradient(
                        colors: [MoodLevel.awesome.accentColor.adaptive.opacity(0.35), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                LineMark(
                    x: .value("Date", point.date),
                    y: .value("Mood", point.score)
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(MoodLevel.awesome.accentColor.adaptive)
                PointMark(
                    x: .value("Date", point.date),
                    y: .value("Mood", point.score)
                )
                .foregroundStyle(point.color)
                .symbolSize(28)
            }
            .chartYScale(domain: 1...5)
            .chartYAxis {
                AxisMarks(values: [1, 3, 5]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                        .foregroundStyle(Color.primary.opacity(0.15))
                    AxisValueLabel {
                        if let v = value.as(Int.self) {
                            Text(v == 5 ? "Great" : (v == 3 ? "Okay" : "Low"))
                                .font(.caption2)
                                .foregroundStyle(SjelText.secondary)
                        }
                    }
                }
            }
            .frame(height: 130)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SjelSpacing.l)
        .sjelCardSurface()
    }

    private var triggersChartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Top Triggers")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Chart(store.topTriggers.prefix(6), id: \.name) { item in
                BarMark(
                    x: .value("Count", item.count),
                    y: .value("Trigger", item.name)
                )
                .foregroundStyle(Color(red: 0.72, green: 0.78, blue: 0.90).adaptive.gradient)
                .cornerRadius(4)
                .annotation(position: .trailing) {
                    Text("\(item.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(SjelText.secondary)
                }
            }
            .chartXAxis(.hidden)
            .frame(height: CGFloat(min(6, store.topTriggers.count)) * 28 + 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SjelSpacing.l)
        .sjelCardSurface()
    }

    private var onDeviceSummaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("On-Device Reflection", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Button(aiSummary == nil ? "Summarize" : "Refresh") {
                    loadingSummary = true
                    let snapshot = store.entries
                    Task {
                        defer { loadingSummary = false }
                        aiSummary = await OnDeviceIntelligence.summarizeRecentMoods(snapshot)
                    }
                }
                .font(.caption.weight(.semibold))
                .disabled(loadingSummary)
            }
            if loadingSummary {
                ProgressView()
                    .controlSize(.small)
            } else if let aiSummary {
                Text(aiSummary)
                    .font(.caption)
                    .foregroundStyle(.primary)
            } else {
                Text("Generates a private 2-sentence reflection locally with Apple Intelligence.")
                    .font(.caption)
                    .foregroundStyle(SjelText.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SjelSpacing.l)
        .sjelCardSurface()
    }

    private func insightCard(title: String, items: [(name: String, count: Int)]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            if items.isEmpty {
                Text("No tags recorded yet.")
                    .font(.caption)
                    .foregroundStyle(SjelText.secondary)
            } else {
                FlowLayout(spacing: 8) {
                    ForEach(items.prefix(8), id: \.name) { item in
                        SjelStatusPill(text: "\(item.name) \(item.count)")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(SjelSpacing.l)
        .sjelCardSurface()
    }
}
