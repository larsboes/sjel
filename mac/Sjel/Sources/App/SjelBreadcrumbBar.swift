import SjelKit
import SwiftUI

/// The path from Today to the selected item, for example Today › Mac › Projects › zod.
/// Each step opens its place; the last step is where you are.
struct SjelBreadcrumbBar: View {
    let trail: [SjelRoute]
    /// The label of a step. A view that knows more (a decision's title) passes its own.
    var title: (SjelRoute) -> String = { $0.title }
    let onOpen: (SjelRoute) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(trail.enumerated()), id: \.offset) { index, route in
                if index > 0 {
                    Image(systemName: "chevron.compact.right")
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                if index == trail.count - 1 {
                    Text(title(route))
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Button(title(route)) { onOpen(route) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(SjelText.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, SjelSpacing.l)
        .padding(.vertical, SjelSpacing.s)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Location")
    }
}
