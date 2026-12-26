import Charts
import SjelKit
import SwiftUI

/// The reserve, the money for bills, the free money and the company limit.
struct FinanceRulesSection: View {
    let guide: FinanceGuide

    var body: some View {
        if let money = guide.money {
            FinanceMetric(label: "Free to invest", value: money.freeEur.map { euros($0) } ?? "No rule yet")
            if let rule = money.reserve { row("Emergency reserve", rule) }
            if let rule = money.keep { row("Kept for card bills", rule) }
            FinanceColumns(title: "Open card bills", subtitle: "Card debt and pending charges", cells: [euros(money.billsEur)], widths: [110])
            if money.billsExceedKeep {
                FinanceGapList(texts: ["The open card bills are higher than the money kept for them."])
            }
        }
        if let limit = guide.limitPct {
            Divider()
            FinanceColumns(title: "Limit per company", subtitle: "Share of securities, with leverage", cells: ["\(limit)%"], widths: [110])
            ForEach(guide.overLimit ?? [], id: \.company) { row in
                FinanceColumns(title: "\(row.company) is above it", cells: [percent(row.exposurePct)], widths: [110])
            }
        }
        if guide.money == nil, guide.limitPct == nil { FinanceNote("Not written yet.") }
        FinanceGapList(texts: guide.gaps.map(\.text))
    }

    private func row(_ title: String, _ rule: FinanceGuide.Rule) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            FinanceColumns(title: title, subtitle: rule.account, cells: ["\(euros(rule.haveEur)) of \(euros(rule.targetEur))"], widths: [110])
            FinanceBar(parts: [.init(value: chartValue(rule.haveEur) ?? 0, color: .teal)], maximum: chartValue(rule.targetEur) ?? 1, height: 8, showsTrack: true)
            if let missing = rule.missingEur, (chartValue(missing) ?? 0) > 0 { FinanceNote("\(euros(missing)) missing") }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One position: its price chart with the planned steps, its figures and the steps as a table.
struct FinancePositionSection: View {
    let position: FinanceGuide.Position
    let limitPct: String?
    var editor: FinanceEditor?
    @State var showsAll = false
    private static let widths: [CGFloat] = [65, 90]

    var body: some View {
        FinancePairs(pairs: [("Value", euros(position.valueEur)), ("Gain", euros(position.gainEur, signed: true)), ("Paid", euros(position.costEur)),
                             ("Of securities", percent(position.exposurePct))])
        chartHeader
        FinancePriceChart(position: position, showsAll: showsAll)
        trend
        if !position.steps.isEmpty {
            Divider()
            let edits = position.steps.indices.map { editor?.values.value?.step($0, of: position) }
            let canEdit = edits.contains { $0 != nil }
            HStack(spacing: SjelSpacing.s) {
                FinanceColumns.header("Step", ["Away", "Gain"], widths: Self.widths)
                if canEdit, let editor { FinanceEditButton(label: "", editor: editor, sheet: nil) }
            }
            ForEach(Array(position.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
                    FinanceColumns(title: "\(step.condition): \(step.action)", subtitle: state(step) + (step.proceedsEur.map { " · brings \(euros($0))" } ?? ""),
                                   cells: [step.awayPct.map { "\($0)%" } ?? "–", step.gainEur.map { euros($0, signed: true) } ?? "–"],
                                   widths: Self.widths)
                        .accessibilityElement(children: .combine)
                    if canEdit, let editor { FinanceEditButton(label: "Edit step \(step.condition)", editor: editor, sheet: edits[index].map(FinanceSheet.step)) }
                }
            }
            FinanceNote(note)
        }
    }

    private var chartHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            FinanceHeading("\(position.chart.name) \(euros(position.chart.priceEur))")
            Spacer()
            Picker("Range", selection: $showsAll) {
                Text("1 year").tag(false)
                Text("Since buying").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
    }

    @ViewBuilder private var trend: some View {
        let chart = position.chart
        let averages = chart.averages.map { "\($0.weeks) weeks \(euros($0.eur))" }.joined(separator: ", ")
        if let below = chart.belowHighPct {
            FinanceNote("\(below)% below the 12-month high of \(euros(chart.highEur)). Low \(euros(chart.lowEur))."
                + (averages.isEmpty ? "" : " Averages: \(averages)."))
        }
    }

    private func state(_ step: FinanceGuide.Step) -> String {
        if step.reached == true { return "Reached · \(step.state == .decided ? "decided" : "proposal")" }
        return switch step.state {
        case .proposed: "Proposal"
        case .decided: "Decided"
        case .done: "Done"
        }
    }

    private var note: String {
        let after = position.afterStepsPct.map { "After all sales on the way up: \($0)% of securities, limit \(limitPct ?? "–")%. " } ?? ""
        return after + "Before tax and fees. Past prices do not predict the next ones."
    }
}

/// Closing prices with the average, the planned steps, the knock-out level and the own trades.
struct FinancePriceChart: View {
    let position: FinanceGuide.Position
    let showsAll: Bool

    var body: some View {
        let candles = showsAll ? position.chart.months : position.chart.weeks
        if candles.isEmpty { FinanceNote("No prices yet.") } else {
            let first = candles[0].start
            VStack(alignment: .leading, spacing: SjelSpacing.s) {
                FinanceLegend(items: [("Price", .teal)] + (showsAll ? [] : [("Average of \(position.chart.averageWeeks) weeks", .violet)])
                    + (position.steps.isEmpty ? [] : [("Planned step", .orange)]))
                Chart {
                    ForEach(candles, id: \.start) { candle in
                        LineMark(x: .value("Date", Self.date(candle.start)), y: .value("Price", chartValue(candle.closeEur) ?? 0), series: .value("Line", "Price"))
                            .foregroundStyle(FinanceColor.teal).lineStyle(StrokeStyle(lineWidth: 2))
                        if !showsAll, let average = chartValue(candle.averageEur) {
                            LineMark(x: .value("Date", Self.date(candle.start)), y: .value("Price", average), series: .value("Line", "Average"))
                                .foregroundStyle(FinanceColor.violet).lineStyle(StrokeStyle(lineWidth: 1.5))
                        }
                    }
                    ForEach(Array(position.steps.filter { $0.state != .done }.enumerated()), id: \.offset) { _, step in
                        level(step.priceEur, "\(step.when == .above ? "↑" : "↓") \(FinanceFormat.whole(chartValue(step.priceEur) ?? 0))", [5, 4], .orange)
                    }
                    if let level = position.chart.knockOutEur { self.level(level, "Worthless at \(FinanceFormat.whole(chartValue(level) ?? 0))", [2, 3], .pink) }
                    ForEach(Array(position.trades.filter { $0.date >= first }.enumerated()), id: \.offset) { _, trade in
                        // A certificate has other prices than its share, so its trade stands on the share price of that time.
                        let price = position.certificate ? candles.last { $0.start <= trade.date }?.closeEur : trade.priceEur
                        PointMark(x: .value("Date", Self.date(trade.date)), y: .value("Price", chartValue(price) ?? 0))
                            .symbol(trade.side == "buy" ? .circle : .square).symbolSize(70).foregroundStyle(Color.primary)
                            .annotation(position: .top, spacing: 2) { Text(trade.side == "buy" ? "Bought" : "Sold").font(.callout) }
                            .accessibilityLabel("\(trade.side == "buy" ? "Bought" : "Sold") \(trade.quantity) on \(fullDay(trade.date))")
                    }
                }
                .chartYAxis { financeEuroAxis() }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                        AxisValueLabel(format: .dateTime.month(.abbreviated).year(.twoDigits)).font(.callout)
                    }
                }
                .frame(height: 230)
                .accessibilityLabel("Price of \(position.chart.name)")
            }
        }
    }

    private func level(_ amount: String, _ text: String, _ dash: [CGFloat], _ color: FinanceColor) -> some ChartContent {
        RuleMark(y: .value("Level", chartValue(amount) ?? 0)).foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 1.2, dash: dash))
            .annotation(position: .top, alignment: .trailing, spacing: 1) { Text(text).font(.callout.monospacedDigit()) }
            .accessibilityLabel(text)
    }

    private static func date(_ key: String) -> Date { (try? Date("\(key)T12:00:00Z", strategy: .iso8601)) ?? .distantPast }
}
