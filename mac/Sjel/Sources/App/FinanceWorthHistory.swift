import Charts
import SjelKit
import SwiftUI

/// `finance worth-history --json`: net worth from the recorded data. Amounts stay strings, days are ISO dates.
struct FinanceWorthHistory: Decodable, Equatable, Sendable {
    struct Point: Decodable, Equatable, Sendable {
        let date: String
        let valueEur: String
        /// An account has no newer data, so its last value goes on.
        let carried: Bool
    }

    struct Series: Decodable, Equatable, Sendable, Identifiable {
        let id: String
        let points: [Point]
    }

    struct Start: Decodable, Equatable, Sendable {
        let name: String
        let from: String
    }

    struct End: Decodable, Equatable, Sendable {
        let name: String
        let to: String
    }

    let asOf: String
    /// The last day with data. Nil without any.
    let last: String?
    /// The first day on which every account has a value.
    let totalFrom: String?
    let series: [Series]
    let starts: [Start]
    let ends: [End]
    let notes: [String]

    static func decode(_ data: Data) throws -> FinanceWorthHistory { try FinanceCLI.decoder.decode(FinanceWorthHistory.self, from: data) }

    /// Part of one line in one style. A line is dashed where it leads to a carried value.
    struct Run: Equatable, Identifiable {
        let id: String
        let points: [Point]
        let isCarried: Bool
    }

    static func runs(_ series: Series) -> [Run] {
        var runs: [Run] = []
        for (from, to) in zip(series.points, series.points.dropFirst()) {
            if let last = runs.last, last.isCarried == to.carried {
                runs[runs.count - 1] = Run(id: last.id, points: last.points + [to], isCarried: last.isCarried)
            } else {
                runs.append(Run(id: "\(series.id)-\(runs.count)", points: [from, to], isCarried: to.carried))
            }
        }
        return runs
    }

    /// What the reader must know about the lines, in one or two sentences.
    var note: String {
        guard let last else { return "" }
        var parts = ["Data to \(fullDay(last))."]
        if let totalFrom {
            if let start = starts.last { parts.append("Net worth starts on \(fullDay(totalFrom)), because \(start.name) has no earlier value.") }
        } else {
            parts.append("There is no total yet, because no day has a value for every account.")
        }
        if series.contains(where: { $0.points.contains(where: \.carried) }) {
            parts.append(ends.isEmpty ? "A dashed line goes on with an older value."
                                      : "A dashed line goes on with an older value. No newer data: \(ends.map(\.name).formatted(.list(type: .and))).")
        }
        return parts.joined(separator: " ")
    }
}

struct FinanceWorthHistorySection: View {
    let history: FinanceWorthHistory
    var height: CGFloat = 220
    @State var selected: Date?

    var body: some View {
        let shown = Self.order.compactMap { style in history.series.first { $0.id == style.id && !$0.points.isEmpty }.map { (style, $0) } }
        if shown.allSatisfy({ $0.1.points.count < 2 }) {
            FinanceNote(history.last == nil ? "No dated values yet. Add a bank file to start the line." : "One day is not a line yet. The next import or broker fetch adds a point.")
        } else {
            FinanceLegend(items: shown.map { ($0.0.name, $0.0.color) })
            chart(shown)
            FinanceNote(history.note)
        }
        FinanceGapList(texts: history.notes)
    }

    struct Style { let id: String, name: String, color: FinanceColor, width: CGFloat }
    /// The total is drawn last, on top of its parts.
    static let order = [Style(id: "total", name: "Net worth", color: .teal, width: 3), Style(id: "securities", name: "Securities", color: .violet, width: 2),
                        Style(id: "liquid", name: "Cash and savings", color: .orange, width: 2)]

    private func chart(_ shown: [(Style, FinanceWorthHistory.Series)]) -> some View {
        Chart {
            ForEach(shown.reversed(), id: \.0.id) { style, series in
                ForEach(FinanceWorthHistory.runs(series)) { run in
                    ForEach(run.points, id: \.date) { point in
                        LineMark(x: .value("Day", Self.day(point.date)), y: .value("Euros", chartValue(point.valueEur) ?? 0), series: .value("Line", run.id))
                            .accessibilityLabel("\(style.name), \(fullDay(point.date))")
                            .accessibilityValue(euros(point.valueEur) + (point.carried ? ", with an older value" : ""))
                    }
                    .foregroundStyle(style.color)
                    .lineStyle(StrokeStyle(lineWidth: style.width, lineCap: run.isCarried ? .butt : .round, lineJoin: .round, dash: run.isCarried ? [5, 4] : []))
                }
                if let last = series.points.last {
                    PointMark(x: .value("Day", Self.day(last.date)), y: .value("Euros", chartValue(last.valueEur) ?? 0))
                        .symbol { Circle().fill(style.color).frame(width: 9, height: 9).padding(2).background(SjelSurface.card, in: Circle()) }
                        .annotation(position: .trailing, spacing: 4) {
                            if labelled(last, in: shown.map(\.1)) { Text(FinanceFormat.axis(chartValue(last.valueEur) ?? 0)).font(.callout.monospacedDigit()).fixedSize() }
                        }
                        .accessibilityHidden(true)
                }
            }
            if let day = selectedDay(shown.map(\.1)) {
                RuleMark(x: .value("Day", Self.day(day))).foregroundStyle(SjelText.secondary).lineStyle(StrokeStyle(lineWidth: 1)).zIndex(-1)
                    .accessibilityHidden(true)
                // The values lie above the lines, the rule below them.
                RuleMark(x: .value("Day", Self.day(day))).foregroundStyle(.clear).zIndex(1)
                    .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) { detail(day, shown) }
                    .accessibilityHidden(true)
            }
        }
        .chartYAxis { financeEuroAxis() }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).year(.twoDigits)).font(.callout).foregroundStyle(SjelText.secondary)
            }
        }
        .chartXScale(range: .plotDimension(startPadding: 4, endPadding: 64))
        .chartXSelection(value: $selected)
        .frame(height: height)
        .accessibilityLabel("Net worth over time")
    }

    /// The end labels stay only while they sit apart. The legend and the pointer give the others.
    private func labelled(_ point: FinanceWorthHistory.Point, in series: [FinanceWorthHistory.Series]) -> Bool {
        let ends = series.compactMap { $0.points.last.flatMap { chartValue($0.valueEur) } }, all = series.flatMap(\.points).compactMap { chartValue($0.valueEur) }
        guard let value = chartValue(point.valueEur), let top = all.max() else { return false }
        let room = (top - min(0, all.min() ?? 0)) * 20 / Double(height)
        return !ends.contains { $0 != value && $0 > value && $0 - value < room }
    }

    /// The recorded day that is closest to the pointer.
    private func selectedDay(_ series: [FinanceWorthHistory.Series]) -> String? {
        guard let selected else { return nil }
        return Set(series.flatMap { $0.points.map(\.date) }).min { abs(Self.day($0).timeIntervalSince(selected)) < abs(Self.day($1).timeIntervalSince(selected)) }
    }

    private func detail(_ day: String, _ shown: [(Style, FinanceWorthHistory.Series)]) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(fullDay(day)).fontWeight(.semibold)
            ForEach(shown, id: \.0.id) { style, series in
                if let point = series.points.first(where: { $0.date == day }) {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 1).fill(style.color).frame(width: 10, height: 3)
                        Text("\(style.name) \(euros(point.valueEur))\(point.carried ? " (older value)" : "")")
                    }
                }
            }
        }
        .font(.callout.monospacedDigit())
        .padding(SjelSpacing.s)
        .background(SjelSurface.card, in: RoundedRectangle(cornerRadius: SjelRadius.inset))
        .overlay(RoundedRectangle(cornerRadius: SjelRadius.inset).strokeBorder(SjelSurface.border))
    }

    private static func day(_ key: String) -> Date { FinanceDay.date(key) ?? .distantPast }
}
