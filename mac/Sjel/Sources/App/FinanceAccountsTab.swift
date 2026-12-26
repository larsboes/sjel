import AppKit
import SjelKit
import SwiftUI

/// The account map, every account by bank, and the imports.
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
                FinanceCardFrame("Imports", feed: store.overview, retry: store.overview.refresh) { FinanceImportsSection(overview: $0, editor: store.editor) }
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

private struct FinanceImportsSection: View {
    let overview: FinanceOverview
    let editor: FinanceEditor
    @State private var copied = false

    var body: some View {
        if overview.isEmpty {
            FinanceNote("Add a bank export to start the ledger.")
        } else if overview.staleAccounts.isEmpty {
            Label { Text("All \(sjelCount(overview.freshness.count, "account")) fresh") } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        }
        ForEach(overview.staleAccounts, id: \.account) { account in
            HStack {
                Label { Text(account.account) } icon: { Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange) }
                Spacer()
                Text("last row \(sjelCount(account.daysSince, "day")) ago").foregroundStyle(SjelText.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        if let uncategorized = overview.uncategorized, uncategorized.count > 0 {
            HStack {
                Text("Uncategorized")
                Spacer()
                Text("\(sjelCount(uncategorized.count, "row")) · \(euros(uncategorized.total))").monospacedDigit()
            }
            .accessibilityElement(children: .combine)
        }
        FinanceNote("Drop CSV or PDF files from your bank anywhere on this page. Sjel sorts them in.")
        Button("Add Files…") { editor.isChoosingFiles = true }.disabled(editor.isWriting)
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
