import SjelKit
import SwiftUI

/// The money flows, the payments to sort, income and spending of each month, the largest categories and the next charges.
struct FinanceSpendingTab: View {
    @Environment(\.financeLayout) private var layout
    let store: FinanceStore

    var body: some View {
        VStack(spacing: SjelSpacing.l) {
            FinanceCardFrame("Where your money goes", feed: store.flows, retry: store.flows.refresh) { FinanceFlowsSection(flows: $0, width: layout.cardWidth) }
            FinanceCardFrame("Sort payments") { FinanceSortSection(editor: store.editor) }
            columns
        }
    }

    private var columns: some View {
        FinanceTwoColumns {
            FinanceCardFrame("Months", feed: store.overview, retry: store.overview.refresh) { overview in
                if overview.months.isEmpty {
                    FinanceNote(overview.isEmpty ? "No transactions in the ledger yet." : "No complete month in the ledger yet.")
                } else {
                    FinanceMonthsSection(months: overview.months)
                }
            }
        } right: {
            if let overview = store.overview.value {
                FinanceCardFrame("Top categories") { FinanceCategoriesSection(categories: overview.categories) }
                FinanceCardFrame("Upcoming charges") { FinanceChargesSection(charges: overview.upcoming) }
            }
        }
    }
}

private struct FinanceMonthsSection: View {
    let months: [FinanceOverview.Month]
    private static let widths: [CGFloat] = [95, 95, 95]

    var body: some View {
        FinanceMonthsChart(months: months, height: 260)
        FinanceColumns.header("Month", ["Income", "Spending", "Net"], widths: Self.widths)
        ForEach(months.reversed(), id: \.month) { month in
            let name = FinanceFormat.month(month.month, .dateTime.month(.wide).year())
            let state = month.rows == 0 ? "No rows" : month.statementChecked ? "Statement checked" : "Not checked"
            let cells = month.rows == 0 ? ["–", "–", "–"] : [euros(month.income), euros(month.spending), euros(month.net, signed: true)]
            FinanceColumns(title: name, subtitle: state, cells: cells, widths: Self.widths)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(month.rows == 0 ? "\(name), no rows"
                    : "\(name), income \(cells[0]), spending \(cells[1]), net \(cells[2]). \(state)")
        }
    }
}

private struct FinanceCategoriesSection: View {
    let categories: [FinanceOverview.Category]
    private static let widths: [CGFloat] = [60, 100, 105]
    private static let limit = 10

    var body: some View {
        if categories.isEmpty { FinanceNote("No spending in the last months.") } else {
            let maximum = categories.compactMap { chartValue($0.total) }.max() ?? 0
            FinanceColumns.header("Category", ["Change", "Per month", "Total"], widths: Self.widths)
            ForEach(categories.prefix(Self.limit), id: \.category) { category in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
                        Text(category.category.capitalized).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Group {
                            if let trend = FinanceTrend(changePct: category.changePct) {
                                FinanceTrendLabel(trend: trend, comparison: "the period before")
                            } else {
                                Text("New").foregroundStyle(SjelText.secondary).help("No spending in the period before")
                            }
                        }
                        .font(.callout.monospacedDigit()).fixedSize()
                        FinanceColumns(title: "", cells: [euros(category.monthlyAvg), euros(category.total)], widths: [100, 105]).fixedSize(horizontal: true, vertical: false)
                    }
                    FinanceBar(parts: [.init(value: chartValue(category.total) ?? 0, color: .orange)], maximum: maximum, height: 8)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct FinanceChargesSection: View {
    let charges: [FinanceOverview.Charge]

    var body: some View {
        if charges.isEmpty { FinanceNote("None found on current accounts.") }
        ForEach(Array(charges.enumerated()), id: \.offset) { _, charge in
            FinanceColumns(title: charge.description, cells: [FinanceFormat.day(charge.nextDate), euros(charge.lastEur)], widths: [80, 105])
                .accessibilityElement(children: .combine)
        }
    }
}
