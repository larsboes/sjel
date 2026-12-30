import Charts
import SjelKit
import SwiftUI

/// Concentration, planned price steps, gains and what a fall would do.
struct FinanceInvestmentsTab: View {
    let store: FinanceStore
    @State private var showStressTests = false
    @State private var showPortfolioBreakdown = false

    var body: some View {
        VStack(spacing: SjelSpacing.l) {
            FinanceCardFrame("Target and actual", feed: store.targets, retry: store.targets.refresh) { FinanceTargetsSection(targets: $0, editor: store.editor) }
            FinanceCardFrame("Companies", feed: store.risk, retry: store.risk.refresh) { FinanceExposureSection(risk: $0) }
            if let guide = store.guide.value {
                FinanceTwoColumns {
                    positions(guide, column: 0)
                } right: {
                    positions(guide, column: 1)
                }
            } else {
                FinanceCardFrame("Price steps", feed: store.guide, retry: store.guide.refresh) { _ in EmptyView() }
            }
            if let risk = store.risk.value, !risk.crashes.isEmpty || !risk.singleFalls.isEmpty || !risk.derivatives.isEmpty {
                SjelCard {
                    DisclosureGroup("Stress tests & leverage", isExpanded: $showStressTests) {
                        VStack(spacing: SjelSpacing.l) {
                            if !risk.crashes.isEmpty { FinanceCardFrame("If everything falls") { FinanceCrashSection(risk: risk) } }
                            if !risk.singleFalls.isEmpty { FinanceCardFrame("If one company falls") { FinanceSingleFallsSection(falls: risk.singleFalls) } }
                            if !risk.derivatives.isEmpty { FinanceCardFrame("Leveraged certificates") { FinanceDerivativesSection(derivatives: risk.derivatives) } }
                        }
                        .padding(.top, SjelSpacing.s)
                    }
                    .font(.headline)
                }
            }
            SjelCard {
                DisclosureGroup("Portfolio breakdown by account", isExpanded: $showPortfolioBreakdown) {
                    FinanceCardFrame("Portfolio", feed: store.netWorth, retry: store.refreshNetWorth) { FinancePortfolioSection(netWorth: $0) }
                        .padding(.top, SjelSpacing.s)
                }
                .font(.headline)
            }
        }
    }
}

private extension FinanceInvestmentsTab {
    func positions(_ guide: FinanceGuide, column: Int) -> some View {
        ForEach(guide.positions.enumerated().filter { $0.offset % 2 == column }.map(\.element)) { position in
            FinanceCardFrame(position.name) { FinancePositionSection(position: position, limitPct: guide.limitPct, editor: store.editor) }
        }
    }
}

/// Every company with its market value and the part that leverage adds.
struct FinanceExposureSection: View {
    let risk: PortfolioRisk

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.m) {
                Text(risk.effectiveHoldings.map { "Your securities are spread like \($0) equal holdings." } ?? "The spread of your securities is unknown.")
                    .fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                if !risk.complete { FinanceIncompletePill() }
            }
            FinanceNote("As of \(fullDay(risk.asOf)). Securities \(euros(risk.securitiesEur)). Percentages are exposure as a share of securities.")
        }
        if risk.companies.isEmpty { FinanceNote("No positions yet.") } else {
            let maximum = risk.companies.compactMap { chartValue($0.exposureEur) }.max() ?? 0
            if risk.companies.contains(where: { $0.leveragedExtra > 0 }) {
                FinanceLegend(items: [("Market value", .teal), ("Extra from leverage", .orange)])
            }
            VStack(spacing: SjelSpacing.s) {
                ForEach(Array(risk.companies.enumerated()), id: \.offset) { _, company in row(company, maximum) }
            }
        }
        FinanceGapList(texts: risk.gaps.map(\.text))
    }

    private func row(_ company: PortfolioRisk.Company, _ maximum: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            FinanceColumns(title: company.fund ? "\(company.name) (fund)" : company.name, cells: [percent(company.exposurePct), euros(company.exposureEur)], widths: [60, 105])
            FinanceBar(parts: [.init(value: (chartValue(company.exposureEur) ?? 0) - company.leveragedExtra, color: .teal),
                               .init(value: company.leveragedExtra, color: .orange)], maximum: maximum, height: 8)
        }
        .help(company.leveragedExtra > 0 ? "Market value \(euros(company.valueEur)), exposure \(euros(company.exposureEur))" : "Market value \(euros(company.valueEur))")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(company.name)\(company.fund ? ", fund" : ""), value \(euros(company.valueEur)), exposure \(euros(company.exposureEur))"
            + (company.exposurePct.map { ", \($0) percent of securities" } ?? ""))
    }
}

private extension PortfolioRisk.Company {
    var leveragedExtra: Double { max(0, (chartValue(exposureEur) ?? 0) - (chartValue(valueEur) ?? 0)) }
}

struct FinanceDerivativesSection: View {
    let derivatives: [PortfolioRisk.Derivative]
    private static let widths: [CGFloat] = [95, 105, 75]

    var body: some View {
        FinanceColumns.header("Certificate", ["Value", "Exposure", "Leverage"], widths: Self.widths)
        ForEach(Array(derivatives.enumerated()), id: \.offset) { _, item in
            FinanceDetailLine("\(item.company): worthless if the share falls \(PortfolioRisk.short(item.knockOutFallPct))" + (item.stale ? ". The data is old." : "")) {
                FinanceColumns(title: item.name, cells: [euros(item.valueEur), euros(item.exposureEur), "\(item.leverage)×"], widths: Self.widths)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(item.name), value \(euros(item.valueEur)), exposure \(euros(item.exposureEur)), leverage \(item.leverage)")
            }
        }
    }
}

/// Net worth now and after each fall.
struct FinanceCrashSection: View {
    let risk: PortfolioRisk
    private static let widths: [CGFloat] = [110, 115]

    var body: some View {
        let bars = [("Now", risk.netWorthEur)] + risk.crashes.map { ("−\(PortfolioRisk.short($0.fallPct))", $0.netWorthAfterEur) }
        FinanceNote("Net worth now and after a fall of all securities.")
        Chart(bars, id: \.0) { name, amount in
            BarMark(x: .value("Fall", name), y: .value("Net worth", chartValue(amount) ?? 0), width: .fixed(44))
                .foregroundStyle(name == "Now" ? FinanceColor.teal : .orange)
                .cornerRadius(4)
                .annotation(position: .top, spacing: 3) { Text(FinanceFormat.whole(chartValue(amount) ?? 0)).font(.callout.monospacedDigit()).fixedSize() }
                .accessibilityLabel(name == "Now" ? "Net worth now" : "Net worth after a fall of \(name.dropFirst())")
                .accessibilityValue(euros(amount))
        }
        .chartXScale(domain: bars.map(\.0))
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel { if let name = value.as(String.self) { Text(name).font(.callout).foregroundStyle(SjelText.secondary) } }
            }
        }
        .chartYAxis { financeEuroAxis() }
        .frame(height: 200)
        .accessibilityLabel("Net worth after a fall")
        FinanceColumns.header("Fall", ["Loss", "Securities after"], widths: Self.widths)
        ForEach(Array(risk.crashes.enumerated()), id: \.offset) { _, crash in
            FinanceDetailLine([crash.lossPct.map { "Loses \($0)% of securities." } ?? "Share of securities unknown.", PortfolioRisk.knockedOut(crash.knockedOut)]
                .filter { !$0.isEmpty }.joined(separator: " ")) {
                FinanceColumns(title: PortfolioRisk.short(crash.fallPct), cells: [euros(crash.lossEur), euros(crash.securitiesAfterEur)], widths: Self.widths)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("If everything falls \(PortfolioRisk.short(crash.fallPct)), loss \(euros(crash.lossEur)), "
                        + "securities after \(euros(crash.securitiesAfterEur))")
            }
        }
        FinanceNote("A simple model, not a forecast. It assumes that everything falls at once and ignores price jumps, spreads and currencies.")
    }
}

struct FinanceSingleFallsSection: View {
    let falls: [PortfolioRisk.SingleFall]
    private static let widths: [CGFloat] = [110, 105]

    var body: some View {
        FinanceColumns.header("Company", ["Loss", "Of net worth"], widths: Self.widths)
        ForEach(Array(falls.enumerated()), id: \.offset) { _, fall in
            FinanceDetailLine(PortfolioRisk.knockedOut(fall.knockedOut)) {
                FinanceColumns(title: "\(fall.name) falls \(PortfolioRisk.short(fall.fallPct))", cells: [euros(fall.lossEur), percent(fall.lossPct)], widths: Self.widths)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("If \(fall.name) falls \(PortfolioRisk.short(fall.fallPct)), loss \(euros(fall.lossEur)), "
                        + (fall.lossPct.map { "\($0) percent of net worth" } ?? "share of net worth unknown"))
            }
        }
    }
}

/// A line of columns with a sentence below it, which wraps in a narrow window.
struct FinanceDetailLine<Columns: View>: View {
    let detail: String
    @ViewBuilder let columns: Columns

    init(_ detail: String, @ViewBuilder columns: () -> Columns) {
        self.detail = detail
        self.columns = columns()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            columns
            if !detail.isEmpty { FinanceNote(detail) }
        }
        .accessibilityElement(children: .combine)
    }
}

struct FinancePortfolioSection: View {
    let netWorth: NetWorth
    @Environment(\.financeLayout) private var layout
    @State private var expanded: Set<Int> = []
    private var widths: [CGFloat] { layout.isWide ? [140, 200, 200] : [60, 110, 110] }

    var body: some View {
        if netWorth.companies.isEmpty {
            FinanceNote("No securities yet.")
        } else {
            FinanceColumns.header("Company", ["Share", "Gain", "Value"], widths: widths)
            ForEach(Array(netWorth.companies.enumerated()), id: \.offset) { index, company in
                let isOpen = expanded.contains(index)
                Button {
                    withAnimation(.snappy) { expanded.formSymmetricDifference([index]) }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(SjelText.secondary)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                        FinanceColumns(title: company.name, subtitle: sjelCount(company.positions, "position"),
                                       cells: cells(company.sharePct, company.gainEur, company.valueEur), widths: widths)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label(company.name, company.sharePct, company.gainEur, company.valueEur))
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                .accessibilityHint("Shows the positions")
                if isOpen {
                    ForEach(Array(netWorth.positions(of: company).enumerated()), id: \.offset) { _, position in
                        FinanceColumns(title: position.name, subtitle: "\(netWorth.accountName(position.account)) · \(position.isin)",
                                       cells: cells(position.sharePct, position.gainEur, position.valueEur), widths: widths)
                            .padding(.leading, SjelSpacing.xl)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(label("\(position.name) in \(netWorth.accountName(position.account))",
                                                      position.sharePct, position.gainEur, position.valueEur))
                    }
                }
            }
            FinanceNote("Share is the share of all securities. A derivative counts with its market value, not with its leveraged exposure.")
        }
    }

    private func cells(_ share: String?, _ gain: String?, _ value: String?) -> [String] {
        [percent(share), euros(gain, signed: true), euros(value)]
    }

    private func label(_ name: String, _ share: String?, _ gain: String?, _ value: String?) -> String {
        "\(name), value \(euros(value)), " + (share.map { "\($0) percent of securities" } ?? "share unknown") + ", gain \(euros(gain, signed: true))"
    }
}
