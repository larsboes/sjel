import SjelKit
import SwiftUI

/// The decisions of the plan. Sjel shows the options but decides nothing.
struct FinancePlanTab: View {
    @Environment(\.financeLayout) private var layout
    let plan: FinanceFeed<FinancePlan>
    let guide: FinanceFeed<FinanceGuide>
    let editor: FinanceEditor

    var body: some View {
        VStack(spacing: SjelSpacing.l) {
            if let value = plan.value {
                let open = value.openDecisions, rest = [.later, .decided].flatMap { state in value.decisions.filter { $0.state == state } }
                if plan.error != nil || open.isEmpty || !value.gaps.isEmpty {
                    FinanceCardFrame("Decisions", feed: plan, retry: plan.refresh) { value in
                        if open.isEmpty { FinanceNote("No open decision.") }
                        FinanceGapList(texts: value.gaps.map(\.text))
                    }
                }
                ForEach(Array(Self.rows(open, width: layout.cardWidth).enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: SjelSpacing.l) {
                        ForEach(row) { FinanceDecisionCard(decision: $0, width: (layout.cardWidth - 3 * SjelSpacing.l * CGFloat(row.count - 1)) / CGFloat(row.count)) }
                    }
                }
                FinanceTwoColumns {
                    if !rest.isEmpty { FinanceCardFrame("Later and decided") { ForEach(rest) { FinanceDecisionRow(decision: $0) } } } else { policy }
                } right: {
                    if !rest.isEmpty { policy }
                }
            } else {
                FinanceCardFrame("Decisions", feed: plan, retry: plan.refresh) { _ in EmptyView() }
                policy
            }
        }
    }

    private var policy: some View {
        FinanceCardFrame("Investment rules", feed: guide, retry: guide.refresh) {
            FinanceRulesSection(guide: $0)
            FinanceRuleControls(editor: editor)
        }
    }

    /// Two decisions share a row when both have few options and the window is wide.
    static func rows(_ decisions: [FinancePlan.Decision], width: CGFloat) -> [[FinancePlan.Decision]] {
        var rows: [[FinancePlan.Decision]] = []
        for decision in decisions {
            if width >= 1100, decision.options.count <= 2, let last = rows.last, last.count == 1, last[0].options.count <= 2 {
                rows[rows.count - 1].append(decision)
            } else {
                rows.append([decision])
            }
        }
        return rows
    }
}

private struct FinanceDecisionCard: View {
    let decision: FinancePlan.Decision
    /// The width inside the card.
    let width: CGFloat

    var body: some View {
        SjelCard {
            HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.m) {
                Text(decision.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                SjelStatusPill(text: decision.timeLeft, systemImage: decision.isOverdue ? "exclamationmark.triangle.fill" : "calendar",
                               tint: decision.isOverdue ? .orange : .secondary)
            }
            if decision.daysLeft != nil, let due = decision.due { FinanceNote("Due \(fullDay(due))") }
            if let choice = decision.choice { Text("Current choice: \(choice)").fixedSize(horizontal: false, vertical: true) }
            if decision.options.isEmpty { FinanceNote("No options yet.") } else { options }
            FinanceNoteLink(path: decision.note)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(decision.title)
    }

    private var options: some View {
        let columns = max(1, min(decision.options.count, Int((width + SjelSpacing.m) / (200 + SjelSpacing.m))))
        let rows = stride(from: 0, to: decision.options.count, by: columns).map { Array(decision.options[$0..<min($0 + columns, decision.options.count)]) }
        return VStack(spacing: SjelSpacing.m) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: SjelSpacing.m) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, option in self.option(option) }
                }
                // The options of one row end on one line.
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func option(_ option: FinancePlan.Option) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            FinanceFlow {
                FinanceHeading(option.name)
                if option.recommended { SjelStatusPill(text: "Recommended", systemImage: "star.fill", tint: .accentColor) }
            }
            ForEach(Array(option.pros.enumerated()), id: \.offset) { _, text in point(text, "plus.circle", "Pro") }
            ForEach(Array(option.cons.enumerated()), id: \.offset) { _, text in point(text, "minus.circle", "Con") }
        }
        .padding(SjelSpacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            let shape = RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous)
            shape.fill(SjelSurface.inset)
            if option.recommended { shape.strokeBorder(Color.accentColor, lineWidth: 1.5) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Option \(option.name)")
    }

    private func point(_ text: String, _ image: String, _ kind: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: image).foregroundStyle(SjelText.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(kind): \(text)")
    }
}

private struct FinanceDecisionRow: View {
    let decision: FinancePlan.Decision

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.m) {
            VStack(alignment: .leading, spacing: 1) {
                Text(decision.title).fixedSize(horizontal: false, vertical: true)
                if let detail { FinanceNote(detail) }
            }
            Spacer(minLength: 0)
            FinanceNoteLink(path: decision.note)
            SjelStatusPill(text: decision.state == .decided ? "Decided" : "Later", systemImage: decision.state == .decided ? "checkmark" : "clock")
        }
        .accessibilityElement(children: .contain)
    }

    private var detail: String? {
        let parts = [decision.choice, decision.state == .later ? decision.due.map { "due \(fullDay($0))" } : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Opens the note of a decision, whose path is inside the vault.
private struct FinanceNoteLink: View {
    let path: String?

    var body: some View {
        if let path { Button("Open Note") { SjelPaths.openInObsidian(path) }.buttonStyle(.sjelLink).help(path) }
    }
}
