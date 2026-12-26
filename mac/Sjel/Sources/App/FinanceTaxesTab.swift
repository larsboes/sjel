import Charts
import SjelKit
import SwiftUI

/// Exemption orders, capital income, losses and the sale plan.
struct FinanceTaxesTab: View {
    let store: FinanceStore

    var body: some View {
        VStack(spacing: SjelSpacing.l) {
            FinanceTwoColumns {
                FinanceCardFrame("Exemption orders", feed: store.taxYear, retry: store.taxYear.refresh) { FinanceOrdersSection(tax: $0) }
            } right: {
                if let tax = store.taxYear.value { FinanceCardFrame("Interest") { FinanceInterestSection(tax: tax) } }
            }
            if let tax = store.taxYear.value, !tax.institutions.isEmpty {
                FinanceCardFrame("Losses, dividends and tax") { FinanceLossesSection(tax: tax) }
            }
            if let plan = store.salePlan {
                FinanceCardFrame("Sale plan", feed: plan, retry: plan.refresh) { FinanceSalePlanSection(plan: $0) }
            } else if store.netWorth.value != nil {
                FinanceCardFrame("Sale plan") { FinanceNote("No sale plan is set.") }
            } else if store.netWorth.error != nil {
                // Net worth names the plan, so its error explains the missing one.
                FinanceCardFrame("Sale plan", feed: store.netWorth, retry: store.refreshNetWorth) { _ in EmptyView() }
            }
        }
    }
}

/// How much of each order is used. All bars share one scale, so a longer bar is a larger order.
struct FinanceOrdersSection: View {
    let tax: TaxYear

    var body: some View {
        HStack(spacing: SjelSpacing.m) {
            FinanceNote("\(String(tax.year)), as of \(fullDay(tax.asOf))")
            if !tax.complete { FinanceIncompletePill() }
        }
        FinancePairs(pairs: [("Allowance", euros(tax.allowanceEur)), ("Assigned in orders", euros(tax.orderedEur)), ("Used", euros(tax.usedEur))]
            + (tax.overAssigned == nil ? [("Not assigned", euros(tax.unassignedEur))] : []))
        if let over = tax.overAssigned {
            Label { Text(TaxYear.overAssignedText(over)).fontWeight(.medium) } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        if tax.institutions.isEmpty { FinanceNote("No banks yet.") } else { Divider() }
        let maximum = tax.institutions.compactMap { chartValue($0.orderEur) }.max() ?? 0
        ForEach(Array(tax.institutions.enumerated()), id: \.offset) { _, bank in
            VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                HStack(alignment: .firstTextBaseline) {
                    FinanceHeading(bank.name)
                    Spacer()
                    if let left = bank.leftEur, bank.usedFraction != nil { Text("\(euros(left)) left").monospacedDigit() }
                }
                if let fraction = bank.usedFraction, let order = chartValue(bank.orderEur) {
                    GeometryReader { space in
                        FinanceBar(parts: [.init(value: fraction, color: .teal)], maximum: 1, showsTrack: true)
                            .frame(width: space.size.width * order / maximum)
                    }
                    .frame(height: 10)
                }
                FinanceNote(bank.orderUse + (bank.statusAsOf.map { " · as of \(fullDay($0))" } ?? " · not checked"))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(bank.name), exemption order")
            .accessibilityValue(bank.orderUse + (bank.leftEur.map { ", \(euros($0)) left" } ?? ""))
        }
        FinanceGapList(texts: tax.listedGaps.map(\.text))
    }
}

/// Interest of each month, split by bank, and the sum of each bank.
struct FinanceInterestSection: View {
    let tax: TaxYear
    @State var showsMonths = false

    /// The banks with their colour. The last colour covers all banks from the fourth on when there are more than four.
    static func colors(_ count: Int) -> [FinanceColor] {
        (0..<count).map { FinanceColor.banks[min($0, FinanceColor.banks.count - 1)] }
    }

    var body: some View {
        let colors = Self.colors(tax.institutions.count)
        if tax.institutions.isEmpty { FinanceNote("No banks yet.") }
        if !tax.months.isEmpty { chart(colors) }
        VStack(spacing: SjelSpacing.s) {
            ForEach(Array(tax.institutions.enumerated()), id: \.offset) { index, bank in
                HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
                    RoundedRectangle(cornerRadius: 3).fill(colors[index]).frame(width: 10, height: 10)
                    FinanceColumns(title: bank.name, subtitle: bank.incomeTo.map { "Income up to \(fullDay($0))" } ?? "Income date unknown",
                                   cells: [euros(bank.interestEur)], widths: [110])
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(bank.name), interest in \(String(tax.year)), \(euros(bank.interestEur))")
            }
        }
        if !tax.months.isEmpty {
            Button(showsMonths ? "Hide Months as Table" : "Show Months as Table") { showsMonths.toggle() }.buttonStyle(.sjelLink)
            if showsMonths { months }
        }
    }

    private func chart(_ colors: [FinanceColor]) -> some View {
        Chart {
            ForEach(Array(tax.institutions.enumerated()), id: \.offset) { index, bank in
                ForEach(bank.months, id: \.month) { month in
                    BarMark(x: .value("Month", month.month), y: .value("Interest", chartValue(month.interestEur) ?? 0), width: .ratio(0.55))
                        .foregroundStyle(colors[index])
                        .accessibilityLabel("\(bank.name), \(FinanceFormat.month(month.month))")
                        .accessibilityValue(euros(month.interestEur))
                }
            }
        }
        .chartXScale(domain: tax.months)
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel {
                    if let key = value.as(String.self) { Text(FinanceFormat.month(key, .dateTime.month(.abbreviated))).font(.callout).foregroundStyle(SjelText.secondary) }
                }
            }
        }
        .chartYAxis { financeEuroAxis() }
        .frame(height: 180)
        .accessibilityLabel("Interest per month and bank")
    }

    private var months: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .trailing, horizontalSpacing: SjelSpacing.xl, verticalSpacing: SjelSpacing.xs) {
                GridRow {
                    Text("Month").gridColumnAlignment(.leading)
                    ForEach(Array(tax.institutions.enumerated()), id: \.offset) { _, bank in Text(bank.name).lineLimit(1) }
                }
                .font(.callout).foregroundStyle(SjelText.secondary).accessibilityHidden(true)
                ForEach(tax.months, id: \.self) { key in
                    let name = FinanceFormat.month(key)
                    GridRow {
                        Text(name).accessibilityHidden(true)
                        ForEach(Array(tax.institutions.enumerated()), id: \.offset) { _, bank in
                            let interest = bank.months.first { $0.month == key }?.interestEur
                            Text(interest.map { euros($0) } ?? "–").monospacedDigit()
                                .accessibilityLabel("\(bank.name), \(name), interest \(euros(interest))")
                        }
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
}

struct FinanceLossesSection: View {
    @Environment(\.financeLayout) private var layout
    let tax: TaxYear

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: SjelSpacing.m, verticalSpacing: SjelSpacing.s) {
            GridRow(alignment: .bottom) {
                Text("Bank").gridColumnAlignment(.leading)
                ForEach(["Share losses", "Other losses", "Dividends", "Tax booked"], id: \.self) { Text($0).multilineTextAlignment(.trailing) }
            }
            .font(.callout).foregroundStyle(SjelText.secondary).accessibilityHidden(true)
            ForEach(Array(tax.institutions.enumerated()), id: \.offset) { _, bank in
                GridRow(alignment: .firstTextBaseline) {
                    Text(bank.name).frame(maxWidth: .infinity, alignment: .leading)
                    cell(bank, "share losses", euros(bank.stockLossEur))
                    cell(bank, "other losses", euros(bank.otherLossEur))
                    cell(bank, "dividends", euros(bank.dividendsEur))
                    cell(bank, "tax booked", bank.taxBooked)
                }
            }
        }
        FinanceNote("Amounts are as booked. Some banks book income after tax, so they need not match the used order.")
    }

    private func cell(_ bank: TaxYear.Institution, _ label: String, _ text: String) -> some View {
        Text(text).monospacedDigit().fixedSize().frame(minWidth: layout.isWide ? 170 : nil, alignment: .trailing)
            .accessibilityLabel("\(bank.name), \(label), \(text)")
    }
}

/// The tax of each scenario, as withheld by the banks and after a tax return.
private struct FinanceTaxComparison: View {
    let plan: SalePlan

    var body: some View {
        let maximum = plan.scenarios.flatMap { [chartValue($0.result.withheld) ?? 0, chartValue($0.result.afterReturn) ?? 0] }.max() ?? 0
        FinanceLegend(items: [("Tax withheld", .orange), ("Tax after a tax return", .teal)])
        Grid(alignment: .leading, horizontalSpacing: SjelSpacing.m, verticalSpacing: SjelSpacing.m) {
            ForEach(plan.scenarios) { scenario in
                GridRow {
                    Text(scenario.name).lineLimit(2).frame(maxWidth: 200, alignment: .leading)
                    VStack(spacing: 2) {
                        bar(scenario.result.withheld, .orange, maximum)
                        bar(scenario.result.afterReturn, .teal, maximum)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(scenario.name), tax withheld \(euros(scenario.result.withheld)), tax after a tax return \(euros(scenario.result.afterReturn))")
            }
        }
    }

    private func bar(_ amount: String, _ color: FinanceColor, _ maximum: Double) -> some View {
        HStack(spacing: SjelSpacing.s) {
            FinanceBar(parts: [.init(value: chartValue(amount) ?? 0, color: color)], maximum: maximum)
            Text(euros(amount)).font(.callout.monospacedDigit()).frame(width: 90, alignment: .trailing)
        }
    }
}

struct FinanceSalePlanSection: View {
    @Environment(\.financeLayout) private var layout
    let plan: SalePlan
    @State private var showsYears = false

    /// The scenarios share the width beside the row names. With many scenarios the table scrolls.
    private var columnWidth: CGFloat {
        min(260, max(120, (layout.cardWidth - 170) / CGFloat(max(1, plan.scenarios.count)) - SjelSpacing.xl))
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
            SjelStatusPill(text: "Estimate")
            FinanceNote("Later years use today’s prices. Order fees are excluded.")
        }
        FinanceTaxComparison(plan: plan)
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: SjelSpacing.xl, verticalSpacing: SjelSpacing.s) {
                GridRow {
                    Text("Scenario").foregroundStyle(SjelText.secondary).accessibilityHidden(true)
                    ForEach(plan.scenarios) { Text($0.name).fontWeight(.semibold).frame(width: columnWidth, alignment: .leading).accessibilityAddTraits(.isHeader) }
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                row("Proceeds") { FinanceFormat.euros($0.proceeds) }
                row("Tax withheld") { FinanceFormat.euros($0.withheld) }
                row("Tax after a tax return") { FinanceFormat.euros($0.afterReturn) }
                row("Share losses left") { $0.shareLossesLeft.formatted(.currency(code: "EUR")) }
                if plan.scenarios.contains(where: { !$0.result.transferFirst.isEmpty }) { row("Transfer first") { names($0.transferFirst) } }
                if plan.scenarios.contains(where: { !$0.result.notSold.isEmpty }) { row("Not sold") { names($0.notSold) } }
                if showsYears { ForEach(years, id: \.self) { key in yearRow(key) } }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        Button(showsYears ? "Hide Banks and Years" : "Show Banks and Years") { showsYears.toggle() }.buttonStyle(.sjelLink)
    }

    private struct YearKey: Hashable { let year: Int, institution: String }

    private var years: [YearKey] {
        Set(plan.scenarios.flatMap { $0.result.years.map { YearKey(year: $0.year, institution: $0.institution) } })
            .sorted { ($0.year, $0.institution) < ($1.year, $1.institution) }
    }

    private func row(_ label: String, value: @escaping (SalePlan.Result) -> String) -> some View {
        GridRow {
            Text(label).foregroundStyle(SjelText.secondary).fixedSize().accessibilityHidden(true)
            ForEach(plan.scenarios) { scenario in
                let text = value(scenario.result)
                Text(text).monospacedDigit().fixedSize(horizontal: false, vertical: true).frame(width: columnWidth, alignment: .leading)
                    .accessibilityLabel("\(scenario.name), \(label), \(text)")
            }
        }
    }

    private func yearRow(_ key: YearKey) -> some View {
        row("\(key.institution) \(String(key.year))") { result in
            guard let year = result.years.first(where: { $0.year == key.year && $0.institution == key.institution }) else { return "–" }
            return """
            Taxable \(FinanceFormat.euros(year.base))
            Allowance used \(FinanceFormat.euros(year.used))
            Tax \(FinanceFormat.euros(year.tax))
            Share losses \(FinanceFormat.euros(year.stockLoss))
            Other losses \(FinanceFormat.euros(year.otherLoss))
            """
        }
    }

    private func names(_ names: [String]) -> String { names.isEmpty ? "–" : names.joined(separator: ", ") }
}
