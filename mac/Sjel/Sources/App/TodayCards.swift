import SjelKit
import SwiftUI

/// One card on Today. `TodayDashboardView.cards` lists them in order of relevance.
struct TodayCard: Identifiable {
    let id: String
    /// The rough height, to balance the columns. It does not size the card.
    let rows: Int
    let isHighlighted: Bool
    let content: AnyView

    init(_ id: String, rows: Int, isHighlighted: Bool = false, @ViewBuilder content: () -> some View) {
        self.id = id
        self.rows = rows
        self.isHighlighted = isHighlighted
        self.content = AnyView(content())
    }
}

enum TodayColumns {
    static func count(width: CGFloat) -> Int {
        switch width {
        case ..<720: 1
        case ..<1080: 2
        default: 3
        }
    }

    /// Puts each card into the shortest column, so the first cards stay at the top.
    static func fill(_ cards: [TodayCard], columns: Int) -> [[TodayCard]] {
        var result = Array(repeating: [TodayCard](), count: max(1, columns))
        var heights = Array(repeating: 0, count: result.count)
        for card in cards {
            let shortest = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            result[shortest].append(card)
            heights[shortest] += card.rows
        }
        return result.filter { !$0.isEmpty }
    }
}

extension EnvironmentValues {
    /// True for the last panel of a column. It grows to the height of the tallest column.
    @Entry var todayPanelFills = false
    @Entry var todayPanelHighlighted = false
}

extension View {
    /// An accent tint for the one card that needs the owner now.
    func todayHighlight(_ isOn: Bool) -> some View { environment(\.todayPanelHighlighted, isOn) }
}

/// The one panel type on Today: a quiet title that opens the section, then one line per item.
struct TodayPanel<Actions: View, Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.sjelCardOpacity) private var opacity
    @Environment(\.todayPanelFills) private var fills
    @Environment(\.todayPanelHighlighted) private var isHighlighted
    private let title: String?
    private let systemImage: String
    private let count: Int
    private let open: (() -> Void)?
    private let actions: Actions
    private let content: Content

    init(_ title: String, systemImage: String, count: Int = 0, open: (() -> Void)? = nil,
         @ViewBuilder actions: () -> Actions, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.count = count
        self.open = open
        self.actions = actions()
        self.content = content()
    }

    /// Without a title, for a panel that is one line itself.
    init(@ViewBuilder content: () -> Content) where Actions == EmptyView {
        title = nil
        systemImage = ""
        count = 0
        open = nil
        actions = EmptyView()
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous)
        let panel = VStack(alignment: .leading, spacing: SjelSpacing.s) {
            if let title {
                HStack(spacing: SjelSpacing.m) {
                    if let open {
                        Button(action: open) { heading(title, opens: true) }.buttonStyle(.plain).help("Open \(title)")
                    } else {
                        heading(title, opens: false)
                    }
                    Spacer(minLength: 0)
                    actions
                }
                .frame(minHeight: 22)
            }
            content
        }
        .padding(.horizontal, SjelSpacing.l)
        .padding(.vertical, SjelSpacing.m)
        .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
        if opacity < 1 {
            let dark = scheme == .dark
            let highlightOpacity = appearsActive ? 0.14 : 0.06
            panel
                .background(isHighlighted ? Color.accentColor.opacity(highlightOpacity) : .clear, in: shape)
                .background(SjelSurface.card.opacity(opacity), in: shape)
                .overlay(shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(dark ? (appearsActive ? 0.22 : 0.14) : (appearsActive ? 0.92 : 0.65)),
                                 .white.opacity(dark ? 0.05 : (appearsActive ? 0.30 : 0.18))],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: dark ? 0.75 : 1
                ))
        } else {
            let highlightOpacity = appearsActive ? 0.14 : 0.06
            panel
                .background(isHighlighted ? Color.accentColor.opacity(highlightOpacity) : .clear, in: shape)
                .background(SjelSurface.card, in: shape)
                .overlay(shape.strokeBorder(SjelSurface.border, lineWidth: 1))
        }
    }

    private func heading(_ title: String, opens: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage).frame(width: 18).accessibilityHidden(true)
            Text(title).fontWeight(.semibold)
            if count > 0 { Text(count, format: .number).monospacedDigit() }
            if opens { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true) }
        }
        .font(.callout)
        .foregroundStyle(SjelText.secondary)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Looks like a search field and opens the command palette, which has the real one.
struct TodaySearchField: View {
    var body: some View {
        Button { NotificationCenter.default.post(name: .sjelTogglePalette, object: nil) } label: {
            HStack(spacing: SjelSpacing.s) {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                Text("Search or run anything")
                Spacer(minLength: SjelSpacing.s)
                Text("⌘K").accessibilityHidden(true)
            }
            .foregroundStyle(SjelText.secondary)
            .padding(.horizontal, SjelSpacing.m)
            .frame(maxWidth: 520, minHeight: 32)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sjel.today.search")
    }
}

/// One item on one line: an optional status icon, the title and a quiet detail.
struct TodayRow: View {
    let title: String
    let detail: String?
    let systemImage: String?
    let tint: Color

    init(_ title: String, detail: String? = nil, systemImage: String? = nil, tint: Color = .secondary) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
            if let systemImage { Image(systemName: systemImage).foregroundStyle(tint).frame(width: 18).accessibilityHidden(true) }
            Text(title).fontWeight(.medium).lineLimit(1).layoutPriority(1)
            if let detail { Text(detail).foregroundStyle(SjelText.secondary).lineLimit(1).help(detail) }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
