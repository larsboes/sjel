import SjelKit
import SwiftUI

/// `finance proposals list --json`: changes that an agent wrote and the owner decides on.
struct FinanceProposals: Decodable, Equatable, Sendable {
    struct Row: Decodable, Equatable, Sendable {
        let label: String
        /// Nil when there is no value.
        let before: String?
        let after: String?
        /// eur, pct, category or text.
        let unit: String
        /// The payments that a category covers.
        let count: Int?
        let totalEur: String?

        func text(_ value: String?) -> String {
            guard let value else { return "Not set" }
            return switch unit {
            case "eur": euros(value)
            case "pct": "\(value)%"
            case "category": FinanceCategory.title(value)
            default: FinanceTargets.title(value)
            }
        }
    }

    struct Proposal: Decodable, Equatable, Sendable, Identifiable {
        let id: String
        /// Names exactly the content that this card shows. `accept` refuses another one.
        let seen: String
        /// waiting, outdated or broken. Only a waiting one can be accepted.
        let state: String
        let title: String
        let reason: String?
        let by: String?
        let at: String?
        let problem: String?
        let preview: [Row]

        var canAccept: Bool { state == "waiting" }
        var time: String? {
            at.flatMap { try? Date($0, strategy: .iso8601) }.map { $0.formatted(date: .abbreviated, time: .shortened) }
        }
    }

    let proposals: [Proposal]

    static func decode(_ data: Data) throws -> FinanceProposals { try FinanceCLI.decoder.decode(FinanceProposals.self, from: data) }
}

/// The waiting proposals as cards. Nothing shows while there is none.
struct FinanceProposalCards: View {
    let editor: FinanceEditor

    var body: some View {
        if let error = editor.proposals.error {
            FinanceCardFrame("Proposals") {
                FinanceErrorLine(error: error, hasValue: editor.proposals.value != nil, title: "Proposals", isLoading: editor.proposals.isLoading, retry: editor.proposals.refresh)
            }
        }
        ForEach(editor.proposals.value?.proposals ?? []) { FinanceProposalCard(proposal: $0, editor: editor) }
    }
}

struct FinanceProposalCard: View {
    let proposal: FinanceProposals.Proposal
    let editor: FinanceEditor
    @State var showsAll = false
    private static let shown = 6

    var body: some View {
        SjelCard {
            HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.m) {
                Text(proposal.title).font(.headline).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if proposal.canAccept { SjelStatusPill(text: "Proposal", systemImage: "sparkles", tint: .accentColor) } else {
                    SjelStatusPill(text: proposal.state == "outdated" ? "Out of date" : "Not readable", systemImage: "exclamationmark.triangle.fill", tint: .orange)
                }
            }
            if let reason = proposal.reason { Text(reason).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            if !proposal.preview.isEmpty { changes }
            if let problem = proposal.problem { FinanceFormError(text: problem) }
            HStack(spacing: SjelSpacing.s) {
                FinanceNote(["From \(proposal.by ?? "an unknown agent")", proposal.time].compactMap { $0 }.joined(separator: " · "))
                Spacer(minLength: SjelSpacing.s)
                Button("Reject") { Task { await editor.reject(proposal) } }
                    .accessibilityLabel("Reject: \(proposal.title)")
                    .accessibilityIdentifier("sjel.finance.reject")
                if proposal.canAccept {
                    Button("Accept") { Task { await editor.accept(proposal) } }.buttonStyle(.borderedProminent)
                        .accessibilityLabel("Accept: \(proposal.title)").accessibilityIdentifier("sjel.finance.accept")
                }
            }
            .disabled(editor.isWriting)
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Proposal: \(proposal.title)")
    }

    private var changes: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: SjelSpacing.m, verticalSpacing: SjelSpacing.s) {
                ForEach(Array((showsAll ? proposal.preview : Array(proposal.preview.prefix(Self.shown))).enumerated()), id: \.offset) { _, row in
                    GridRow {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.label).lineLimit(2)
                            if let count = row.count, count > 1 { FinanceNote("\(sjelCount(count, "payment")), \(euros(row.totalEur))") }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(row.text(row.before)).foregroundStyle(SjelText.secondary)
                        Image(systemName: "arrow.right").font(.caption.weight(.semibold)).foregroundStyle(SjelText.secondary)
                        Text(row.text(row.after)).fontWeight(.semibold)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(row.label): now \(row.text(row.before)), then \(row.text(row.after))"
                        + (row.count.map { $0 > 1 ? ", for \($0) payments" : "" } ?? ""))
                }
            }
            // The owner accepts everything, so everything must be in reach.
            if proposal.preview.count > Self.shown {
                Button(showsAll ? "Show Fewer" : "Show All \(proposal.preview.count) Changes") { showsAll.toggle() }.buttonStyle(.sjelLink)
            }
        }
        .padding(SjelSpacing.m)
        .background(SjelSurface.inset, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
    }
}
