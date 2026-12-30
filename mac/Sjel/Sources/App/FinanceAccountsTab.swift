import AppKit
import SjelKit
import SwiftUI

/// The account map, every account by bank, and the data sources.
struct FinanceAccountsTab: View {
    @Environment(\.financeLayout) private var layout
    let store: FinanceStore

    var body: some View {
        VStack(spacing: SjelSpacing.l) {
            FinanceCardFrame("Account map", feed: store.plan, retry: store.plan.refresh) { plan in
                FinanceAccountMap(plan: plan, accounts: store.netWorth.value?.accounts ?? [], width: layout.cardWidth)
            }
            FinanceTwoColumns {
                FinanceCardFrame("Accounts", feed: store.netWorth, retry: store.refreshNetWorth) { FinanceAccountsSection(netWorth: $0, editor: store.editor) }
            } right: {
                FinanceCardFrame("Data sources", feed: store.sources, retry: store.sources.refresh) {
                    FinanceSourcesSection(sources: $0, editor: store.editor)
                    if let overview = store.overview.value { FinanceImportsSection(overview: overview) }
                }
            }
        }
    }
}

private struct FinanceAccountsSection: View {
    let netWorth: NetWorth
    let editor: FinanceEditor

    var body: some View {
        let typed = editor.values.value?.accounts ?? []
        let groups = netWorth.accountGroups
        if groups.isEmpty { FinanceNote("No accounts yet.") }
        ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            if let institution = group.institution { FinanceHeading(institution) } else if groups.count > 1 { FinanceHeading("Other accounts") }
            ForEach(group.accounts) { account in
                HStack(spacing: SjelSpacing.s) {
                    FinanceAccountRow(account: account)
                    if !typed.isEmpty {
                        FinanceEditButton(label: "Edit \(account.name)", editor: editor,
                                          sheet: typed.first { $0.id == account.id }.map { .account($0, isDebt: account.kind == "debt") })
                    }
                }
            }
        }
        if !netWorth.gaps.isEmpty {
            Divider()
            FinanceGapList(texts: netWorth.gaps.map(\.text))
        }
    }
}

struct FinanceAccountRow: View {
    let account: NetWorth.Account

    var body: some View {
        HStack(spacing: SjelSpacing.m) {
            VStack(alignment: .leading, spacing: 1) {
                Text(account.name).lineLimit(1)
                Text(detail).font(.callout).foregroundStyle(SjelText.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            switch account.state {
            case .current: EmptyView()
            case .stale: SjelStatusPill(text: "Stale", systemImage: "clock.badge.exclamationmark", tint: .orange)
            case .missing: SjelStatusPill(text: "Missing", systemImage: "questionmark.circle", tint: .orange)
            }
            Text(euros(account.valueEur)).monospacedDigit().fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts = [NetWorth.kindName(account.kind)]
        parts.append(account.asOf.map { "data from \(fullDay($0))" } ?? "no data yet")
        if let days = account.daysOld { parts.append(days == 0 ? "today" : "\(sjelCount(days, "day")) old") }
        return parts.joined(separator: " · ")
    }
}

/// What the ledger still needs besides new data.
private struct FinanceImportsSection: View {
    let overview: FinanceOverview
    @State private var copied = false

    var body: some View {
        if let uncategorized = overview.uncategorized, uncategorized.count > 0 {
            HStack {
                Text("Uncategorized")
                Spacer()
                Text("\(sjelCount(uncategorized.count, "row")) · \(euros(uncategorized.total))").monospacedDigit()
            }
            .accessibilityElement(children: .combine)
        }
        FinanceNote("Drop CSV or PDF files from your bank anywhere on this page. Sjel checks each one against its balance.")
        // Sjel does these two in the window. The others need the terminal.
        if let action = overview.nextActions.first(where: { !["import", "categorize"].contains($0.kind) }) {
            Divider()
            Text("Also: \(action.title)").fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: SjelSpacing.m) {
                Text(action.command).font(.callout.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(SjelSpacing.s)
                    .background(SjelSurface.inset, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                Button(copied ? "Copied" : "Copy") { copy(action.command) }
                    .accessibilityLabel(copied ? "Copied" : "Copy command")
                    .accessibilityIdentifier("sjel.finance.copyCommand")
            }
            FinanceNote("Run it from ~/Developer/sjel. Replace a name in <angle brackets> with your file.")
        }
    }

    private func copy(_ command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = true
        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
    }
}
