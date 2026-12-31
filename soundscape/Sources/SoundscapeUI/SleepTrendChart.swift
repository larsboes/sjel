import Charts
import SjelKit
import SoundscapeKit
import SwiftUI

/// One bar for each of the last nights, with the average as a line. Tap or point at a night to read it.
struct SleepTrendChart: View {
    let trend: SleepTrend
    @State private var selected: Date?
    @Environment(\.colorScheme) private var colorScheme

    private var shown: SleepTrend.Night? {
        selected.flatMap(trend.night(at:)) ?? trend.nights.last
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top) { night; Spacer(minLength: SjelSpacing.m); average(.trailing) }
                VStack(alignment: .leading, spacing: SjelSpacing.s) { night; average(.leading) }
            }
            chart
        }
    }

    @ViewBuilder
    private var night: some View {
        if let shown {
            figure(shown.day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)), Self.hours(shown.hours), .leading)
        }
    }

    private func average(_ side: HorizontalAlignment) -> some View { figure("Average", Self.hours(trend.average), side) }

    private func figure(_ title: String, _ value: String, _ side: HorizontalAlignment) -> some View {
        VStack(alignment: side, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(SjelText.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var chart: some View {
        let accent = nightAccent.readable(in: colorScheme)
        return Chart {
            ForEach(trend.nights) { night in
                BarMark(x: .value("Night", night.day, unit: .day), y: .value("Hours", night.hours), width: .ratio(0.72))
                    .foregroundStyle(accent.opacity(night == shown ? 1 : 0.45))
                    .cornerRadius(3)
                    .accessibilityLabel(night.day.formatted(date: .abbreviated, time: .omitted))
                    .accessibilityValue(Self.hours(night.hours))
            }
            RuleMark(y: .value("Average", trend.average))
                .foregroundStyle(SjelText.secondary)
                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                .accessibilityHidden(true)
        }
        .chartXScale(domain: trend.range.lowerBound...trend.range.upperBound.addingTimeInterval(86_400))
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0, 4, 8]) { value in
                AxisGridLine()
                AxisValueLabel { if let hours = value.as(Int.self) { Text("\(hours) h") } }
            }
        }
        .chartXSelection(value: $selected)
        #if os(iOS)
        // The standard gesture needs a hold and forgets the night when the finger lifts.
        // A drag gesture here stops the page from scrolling, so there is only the tap.
        .chartGesture { chart in
            SpatialTapGesture().onEnded { chart.selectXValue(at: $0.location.x) }
        }
        #endif
        .frame(height: 130)
        .accessibilityIdentifier("soundscape.sleep.trend")
    }

    /// `7 h 5 min`, as Apple Health writes it.
    static func hours(_ hours: Double) -> String {
        Duration.seconds((hours * 60).rounded() * 60).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
    }
}
