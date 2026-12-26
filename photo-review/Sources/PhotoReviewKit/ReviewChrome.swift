import SjelKit
import SwiftUI

struct ReviewScopeHeader: View {
    let scopeTitle: String
    let scopeIcon: String
    let status: String
    let scopeProgress: ReviewPage.ScopeProgress?
    let reviewedInBatch: Int
    let batchCount: Int
    let isJournal: Bool

    var body: some View {
        HStack(spacing: SjelSpacing.m) {
            Label(scopeTitle, systemImage: scopeIcon)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, SjelSpacing.xs)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
                .foregroundStyle(.primary)

            Text(status)
                .font(.caption)
                .foregroundStyle(SjelText.secondary)
                .lineLimit(1)

            Spacer(minLength: 8)

            if let scopeProgress {
                Text(scopeProgressText(scopeProgress))
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.primary)
            }
        }
    }

    private func scopeProgressText(_ progress: ReviewPage.ScopeProgress) -> String {
        let qualifier = progress.estimatedBatches ? "about " : ""
        let batch = "Batch \(progress.batchNumber.formatted()) of \(qualifier)\(progress.totalBatches.formatted())"
        if isJournal {
            let start = min(progress.totalCount, progress.completedBeforeBatch + 1)
            let end = min(progress.totalCount, progress.completedBeforeBatch + max(batchCount, progress.batchCount))
            return "\(batch) · items \(start.formatted())–\(end.formatted()) of \(progress.totalCount.formatted())"
        }
        let totalReviewed = progress.reviewed(inBatch: reviewedInBatch)
        return "\(batch) · \(totalReviewed.formatted()) of \(progress.totalCount.formatted()) reviewed"
    }
}

public struct ReviewShortcutItem: Sendable {
    public let key: String
    public let label: String

    public init(key: String, label: String) {
        self.key = key
        self.label = label
    }
}

public struct ReviewShortcutLegend: View {
    let items: [ReviewShortcutItem]

    public init(items: [ReviewShortcutItem]) {
        self.items = items
    }

    public var body: some View {
        HStack(spacing: SjelSpacing.m) {
            ForEach(items, id: \.key) { item in
                HStack(spacing: SjelSpacing.xs) {
                    Text(item.key)
                        .font(.caption2.weight(.semibold).monospaced())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.primary)
                    Text(item.label)
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(SjelSurface.card, in: RoundedRectangle(cornerRadius: SjelRadius.inset))
    }
}

struct ReviewShortcutsBar: View {
    let isJournal: Bool
    let hasReviewLater: Bool

    private var items: [ReviewShortcutItem] {
        if isJournal {
            return [
                ReviewShortcutItem(key: "↑↓←→", label: "Move"),
                ReviewShortcutItem(key: "J", label: "Shortlist"),
                ReviewShortcutItem(key: "Space", label: "Compare"),
            ]
        }
        var list = [ReviewShortcutItem(key: "↑↓←→", label: "Move")]
        list += ReviewDecisionKey.legend(hasReviewLater: hasReviewLater)
        list += [
            ReviewShortcutItem(key: "Space", label: "Compare"),
            ReviewShortcutItem(key: "⌘Z", label: "Undo"),
        ]
        return list
    }

    var body: some View {
        ReviewShortcutLegend(items: items)
    }
}
