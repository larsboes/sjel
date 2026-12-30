import SjelKit
import SwiftUI

/// Left: where the owner stands. Right: what needs a decision. Each row and tile opens the tab that owns its fact.
struct FinanceOverviewTab: View {
    let store: FinanceStore
    let open: (FinanceTab) -> Void

    var body: some View {
        VStack(spacing: SjelSpacing.l) {
            FinanceTwoColumns {
                FinanceCardFrame("Net worth", feed: store.netWorth, retry: store.refreshNetWorth) { FinanceNetWorthSection(netWorth: $0) }
                FinanceCardFrame("Over time", feed: store.worthHistory, retry: store.worthHistory.refresh) { FinanceWorthHistorySection(history: $0) }
            } right: {
                FinanceProposalCards(editor: store.editor)
                tiles
                FinanceNextCard(store: store, open: open)
            }
            FinanceCardFrame("Income and spending", feed: store.overview, retry: store.overview.refresh) { overview in
                if overview.months.isEmpty { FinanceNote("No complete month in the ledger yet.") } else { FinanceMonthsChart(months: overview.months) }
            }
        }
    }

    private var tiles: some View {
        HStack(alignment: .top, spacing: SjelSpacing.l) {
            let interest = FinanceNext.sum(store.taxYear.value?.institutions.map(\.interestEur))
            let left = FinanceNext.sum(store.taxYear.value?.institutions.map(\.leftEur))
            FinanceTile(label: store.taxYear.value.map { "Interest in \(String($0.year))" } ?? "Interest this year", value: interest.text,
                        detail: interest.detail, failed: store.taxYear.error != nil, isLoading: store.taxYear.isLoading) { open(.taxes) }
            FinanceTile(label: "Exemption orders left", value: left.text, detail: left.detail,
                        failed: store.taxYear.error != nil, isLoading: store.taxYear.isLoading) { open(.taxes) }
            let company = store.risk.value?.largestCompany
            FinanceTile(label: "Largest company", value: store.risk.value == nil ? nil : company?.exposurePct.map { "\($0)%" } ?? (company == nil ? "None" : "Unknown"),
                        detail: company.map { $0.exposureEur == $0.valueEur ? $0.name : "\($0.name), with leverage" }, failed: store.risk.error != nil, isLoading: store.risk.isLoading) { open(.investments) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What needs the owner: reached price steps, card bills, open decisions by due date, old or missing data, then an unfinished plan.
struct FinanceNext: Equatable {
    struct Row: Equatable {
        let text: String
        let detail: String?
        let systemImage: String
        let isWarning: Bool
        let tab: FinanceTab
    }

    let rows: [Row]

    init(plan: FinancePlan?, netWorth: NetWorth?, tax: TaxYear?, guide: FinanceGuide? = nil, targets: FinanceTargets? = nil) {
        let decisions = (plan?.openDecisions ?? []).map {
            Row(text: $0.title, detail: $0.timeLeft, systemImage: $0.isOverdue ? "exclamationmark.triangle.fill" : "signpost.right",
                isWarning: $0.isOverdue, tab: .plan)
        }
        let accounts = (netWorth?.gaps ?? []).map {
            Row(text: $0.text, detail: nil, systemImage: $0.reason == "missing" ? "questionmark.circle" : "clock.badge.exclamationmark", isWarning: true, tab: .accounts)
        }
        let over = tax?.overAssigned.map {
            [Row(text: TaxYear.overAssignedText($0), detail: nil, systemImage: "exclamationmark.triangle.fill", isWarning: true, tab: .taxes)]
        } ?? []
        let taxes = (tax?.listedGaps ?? []).map { Row(text: $0.text, detail: nil, systemImage: "questionmark.circle", isWarning: true, tab: .taxes) }
        let steps = (guide?.reachedSteps ?? []).map { Row(text: $0, detail: nil, systemImage: "bell.badge", isWarning: true, tab: .investments) }
        let bills = guide?.money?.billsExceedKeep == true
            ? [Row(text: "Open card bills are higher than the money kept for them.", detail: nil, systemImage: "creditcard.trianglebadge.exclamationmark", isWarning: true, tab: .plan)] : []
        var plan: [Row] = []
        if let targets, !targets.holdings.isEmpty {
            let open = targets.unmapped.count, missing = targets.policy.missing.count
            if open > 0 { plan.append(Row(text: "\(sjelCount(open, "holding")) without a class", detail: nil, systemImage: "tag", isWarning: false, tab: .investments)) }
            if missing > 0 { plan.append(Row(text: "Investment plan: \(sjelCount(missing, "decision")) missing", detail: nil, systemImage: "list.bullet.clipboard", isWarning: false, tab: .investments)) }
        }
        rows = steps + bills + decisions + over + accounts + taxes + plan
    }

    /// The known amounts together, and how many are unknown. The text is nil before the first result.
    static func sum(_ amounts: [String?]?) -> (text: String?, detail: String?) {
        guard let amounts else { return (nil, nil) }
        let known = amounts.compactMap { $0.flatMap { Decimal(string: $0) } }, missing = amounts.count - known.count
        return (known.isEmpty ? "Unknown" : known.reduce(0, +).formatted(.currency(code: "EUR")),
                missing > 0 && !known.isEmpty ? "\(sjelCount(missing, "bank")) unknown" : nil)
    }
}

private struct FinanceNextCard: View {
    let store: FinanceStore
    let open: (FinanceTab) -> Void

    var body: some View {
        // The plan can be missing while the accounts still have something to show, so the error stands above the rows.
        FinanceCardFrame("Next") {
            let rows = FinanceNext(plan: store.plan.value, netWorth: store.netWorth.value, tax: store.taxYear.value, guide: store.guide.value,
                                   targets: store.targets.value).rows
            if let error = store.plan.error {
                FinanceErrorLine(error: error, hasValue: store.plan.value != nil, title: "Decisions", isLoading: store.plan.isLoading, retry: store.plan.refresh)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Button { open(row.tab) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
                        Image(systemName: row.systemImage).foregroundStyle(row.isWarning ? AnyShapeStyle(.orange) : AnyShapeStyle(SjelText.secondary))
                            .frame(width: 20).accessibilityHidden(true)
                        Text(row.text).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: SjelSpacing.s)
                        if let detail = row.detail {
                            Text(detail).fontWeight(row.isWarning ? .semibold : .regular)
                                .foregroundStyle(row.isWarning ? AnyShapeStyle(.primary) : AnyShapeStyle(SjelText.secondary)).fixedSize()
                        }
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(SjelText.secondary).accessibilityHidden(true)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Opens \(row.tab.title)")
            }
            if rows.isEmpty, store.plan.error == nil {
                FinanceNote(store.isLoading ? "Reading the ledger…" : "No open decision and no old data.")
            }
        }
    }
}

/// One figure that opens its tab. The error itself and Retry are there.
private struct FinanceTile: View {
    let label: String
    let value: String?
    let detail: String?
    let failed: Bool
    let isLoading: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: SjelSpacing.xs) {
                    Text(shownValue).font(.title2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    if failed { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Last refresh failed") }
                }
                Text(label).font(.callout).foregroundStyle(SjelText.secondary).lineLimit(2)
                if let detail { Text(detail).font(.callout).foregroundStyle(SjelText.secondary).lineLimit(2) }
            }
            .multilineTextAlignment(.leading)
            .padding(SjelSpacing.m)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .sjelCardSurface()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private var shownValue: String { value ?? (failed ? "No data" : isLoading ? "…" : "–") }
}

private struct FinanceNetWorthSection: View {
    let netWorth: NetWorth

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.m) {
                Text(euros(netWorth.totalEur)).font(.largeTitle.weight(.semibold))
                    .accessibilityLabel("Total \(euros(netWorth.totalEur))")
                if !netWorth.complete { FinanceIncompletePill() }
            }
            FinanceNote(netWorth.complete ? "As of \(fullDay(netWorth.asOf))"
                                          : "As of \(fullDay(netWorth.asOf)). Some data is old or missing, so the real total can differ.")
        }
        HStack(spacing: SjelSpacing.xl) {
            FinanceMetric(label: "Assets", value: euros(netWorth.assetsEur))
            FinanceMetric(label: "Debts", value: euros(netWorth.debtsEur))
        }
        if !netWorth.byKind.isEmpty {
            FinanceKindBar(kinds: netWorth.byKind)
        }
    }
}

/// Cash, savings and securities as parts of one bar. The rows below are its legend and its values.
private struct FinanceKindBar: View {
    let kinds: [NetWorth.KindTotal]
    private static let widths: [CGFloat] = [70, 120]

    var body: some View {
        GeometryReader { space in
            let parts = kinds.compactMap { kind in Self.color(kind.kind).flatMap { color in chartValue(kind.totalEur).map { (kind, max(0, $0), color) } } }
                .filter { $0.1 > 0 }
            let total = parts.reduce(0) { $0 + $1.1 }, free = space.size.width - 2 * CGFloat(max(0, parts.count - 1))
            HStack(spacing: 2) {
                ForEach(parts, id: \.0.kind) { kind, value, color in
                    RoundedRectangle(cornerRadius: 4).fill(color).frame(width: max(1, free * value / total))
                }
            }
        }
        .frame(height: 24)
        .accessibilityHidden(true)
        VStack(spacing: SjelSpacing.s) {
            ForEach(kinds, id: \.kind) { kind in
                HStack(spacing: SjelSpacing.s) {
                    RoundedRectangle(cornerRadius: 3).fill(Self.color(kind.kind).map { AnyShapeStyle($0) } ?? AnyShapeStyle(.clear)).frame(width: 10, height: 10)
                    FinanceColumns(title: NetWorth.kindName(kind.kind), cells: [percent(kind.sharePct), euros(kind.totalEur)], widths: Self.widths)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(NetWorth.kindName(kind.kind)), \(euros(kind.totalEur))" + (kind.sharePct.map { ", \($0) percent" } ?? ""))
            }
        }
    }

    private static func color(_ kind: String) -> FinanceColor? {
        switch kind {
        case "cash": .tealLight
        case "savings": .tealMedium
        case "securities": .tealStrong
        default: nil
        }
    }
}
