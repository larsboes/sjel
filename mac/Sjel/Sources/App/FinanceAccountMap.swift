import AppKit
import SjelKit
import SwiftUI

/// Where money sits and how it flows in a year, as a graph or as a list.
struct FinanceAccountMap: View {
    let plan: FinancePlan
    let accounts: [NetWorth.Account]
    let width: CGFloat
    /// A scroll bar that always shows covers the lowest 15 pt.
    private static let scrollBarRoom: CGFloat = 20
    @State private var selected: String?
    @State private var showsList: Bool

    init(plan: FinancePlan, accounts: [NetWorth.Account], width: CGFloat, selected: String? = nil, showsList: Bool = false) {
        self.plan = plan
        self.accounts = accounts
        self.width = width
        _selected = State(initialValue: selected)
        _showsList = State(initialValue: showsList)
    }

    var body: some View {
        if plan.nodes.isEmpty {
            FinanceNote("The plan names no accounts yet.")
            FinanceGapList(texts: plan.gaps.map(\.text))
        } else {
            HStack(alignment: .firstTextBaseline) {
                FinanceNote("Yearly amounts from \(fullDay(plan.from)) to \(fullDay(plan.asOf)).")
                Spacer()
                Button(showsList ? "Show Map" : "Show List") { showsList.toggle() }.buttonStyle(.sjelLink)
            }
            if showsList { list } else {
                map
                legend
            }
            if let node = plan.nodes.first(where: { $0.id == selected }), !showsList { detail(node) }
        }
    }

    // MARK: Map

    @ViewBuilder private var map: some View {
        let drawing = FinanceMapDrawing(plan: plan, width: width)
        if drawing.layout.size.width > width + 1 {
            FinanceNote("Scroll sideways to see the whole map.")
            ScrollView(.horizontal) { graph(drawing).padding(.bottom, Self.scrollBarRoom) }
        } else {
            graph(drawing).frame(maxWidth: .infinity)
        }
    }

    private func graph(_ drawing: FinanceMapDrawing) -> some View {
        let layout = drawing.layout
        return ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ForEach(plan.nodes) { node in
                    if let frame = layout.nodes[node.id] {
                        nodeButton(node).frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Places")
            ZStack(alignment: .topLeading) {
                ForEach(layout.routes, id: \.link) { route in
                    line(route, plan.links[route.link])
                    label(plan.links[route.link]).frame(width: route.label.width, height: route.label.height)
                        .offset(x: route.label.minX, y: route.label.minY)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Links")
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        // Room for the outline of the first and last node.
        .padding(1)
    }

    private func isLit(_ link: FinancePlan.Link) -> Bool { selected != nil && (link.from == selected || link.to == selected) }
    private func isDimmed(_ link: FinancePlan.Link) -> Bool { selected != nil && !isLit(link) }

    private func nodeButton(_ node: FinancePlan.Node) -> some View {
        let shape = RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous), isSelected = selected == node.id
        return Button { selected = isSelected ? nil : node.id } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(node.name).font(.body.weight(.semibold)).lineLimit(2)
                Text(node.role).font(.callout).foregroundStyle(SjelText.secondary).lineLimit(2)
                if let value = node.valueEur { Text(euros(value)).font(.callout.monospacedDigit()).lineLimit(1) }
                if let state = node.state.label { Text(state).font(.callout.weight(.semibold)) }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, FinanceMapDrawing.nodePadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(SjelSurface.inset, in: shape)
            .overlay {
                shape.strokeBorder(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(SjelText.secondary.opacity(0.6)),
                                   style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: node.state == .closing ? [6, 4] : node.state == .planned ? [2, 3] : []))
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel([node.name, node.role, node.valueEur.map { euros($0) }, node.state.label].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Highlights its links and shows its accounts")
    }

    private func line(_ route: FinanceMapLayout.Route, _ link: FinancePlan.Link) -> some View {
        let color = isLit(link) ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(SjelText.secondary)
        let width = link.lineWidth, head = 7 + width, back = route.pointsRight ? -head : head
        return ZStack(alignment: .topLeading) {
            Path { path in
                for (index, curve) in route.curves.enumerated() {
                    // The line stops inside the arrow head, so it does not blunt the tip.
                    let isLast = index == route.curves.count - 1
                    let end = isLast ? CGPoint(x: curve.end.x + back * 0.8, y: curve.end.y) : curve.end
                    path.move(to: curve.start)
                    path.addCurve(to: end, control1: curve.control1, control2: curve.control2)
                }
            }
            .stroke(color, style: link.state.stroke(width))
            Path { path in
                path.move(to: route.tip)
                path.addLine(to: CGPoint(x: route.tip.x + back, y: route.tip.y - head * 0.55))
                path.addLine(to: CGPoint(x: route.tip.x + back, y: route.tip.y + head * 0.55))
                path.closeSubpath()
            }
            .fill(color)
        }
        .opacity(isDimmed(link) ? 0.3 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func label(_ link: FinancePlan.Link) -> some View {
        VStack(spacing: 0) {
            Text(link.label).lineLimit(2).foregroundStyle(.primary)
            Text(link.yearText).monospacedDigit().foregroundStyle(SjelText.secondary)
            if let state = link.state.label { Text(state).fontWeight(.semibold) }
        }
        .font(.callout)
        .multilineTextAlignment(.center)
        .fontWeight(isLit(link) ? .semibold : .regular)
        .opacity(isDimmed(link) ? 0.45 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(plan.sentence(link))
    }

    private var legend: some View {
        FinanceFlow(spacing: SjelSpacing.l) {
            ForEach(FinancePlan.Link.State.allCases.filter { state in plan.links.contains { $0.state == state } }, id: \.self) { state in
                HStack(spacing: 6) {
                    Path { $0.move(to: CGPoint(x: 1, y: 5)); $0.addLine(to: CGPoint(x: 33, y: 5)) }
                        .stroke(SjelText.secondary, style: state.stroke(2)).frame(width: 34, height: 10)
                    Text(state.label ?? "Active")
                }
            }
            if !plan.links.isEmpty { Text("A thicker line carries more per year.") }
        }
        .font(.callout).foregroundStyle(SjelText.secondary)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func detail(_ node: FinancePlan.Node) -> some View {
        let own = plan.accounts(of: node, in: accounts)
        Divider()
        FinanceHeading("Accounts at \(node.name)")
        if own.isEmpty { FinanceNote("The plan names no account here.") }
        ForEach(own) { FinanceAccountRow(account: $0) }
    }

    // MARK: List

    @ViewBuilder private var list: some View {
        FinanceHeading("Places")
        ForEach(plan.nodes) { node in
            FinanceColumns(title: node.name, subtitle: [node.role, node.state.label].compactMap { $0 }.joined(separator: " · "),
                           cells: [node.valueEur.map { euros($0) } ?? "–"], widths: [130])
                .accessibilityElement(children: .combine)
        }
        Divider()
        FinanceHeading("Links")
        ForEach(Array(plan.links.enumerated()), id: \.offset) { _, link in
            FinanceColumns(title: "\(plan.name(link.from)) → \(plan.name(link.to))",
                           subtitle: [link.label, link.count.map { sjelCount($0, "transfer") }, link.state.label].compactMap { $0 }.joined(separator: " · "),
                           cells: [link.yearText], widths: [130])
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(plan.sentence(link))
        }
    }
}

/// The text sizes of the map and the layout that they lead to.
struct FinanceMapDrawing {
    static let nodePadding: CGFloat = 10
    let layout: FinanceMapLayout

    init(plan: FinancePlan, width: CGFloat) {
        let sketch = plan.nodes.map { FinanceMapLayout.Node(id: $0.id, column: $0.column, height: 0) }
        let loops = FinanceMapLayout.loopsBehindLast(sketch, plan.links.map { .init(from: $0.from, to: $0.to, label: .zero) })
        let widths = FinanceMapLayout.widths(columns: Set(plan.nodes.map(\.column)).count, loops: loops, width: width - 2)
        let body = NSFont.preferredFont(forTextStyle: .body), callout = NSFont.preferredFont(forTextStyle: .callout)
        let strong = NSFont.systemFont(ofSize: body.pointSize, weight: .semibold), state = NSFont.systemFont(ofSize: callout.pointSize, weight: .semibold)
        layout = FinanceMapLayout(
            nodes: plan.nodes.map { node in
                let inner = widths.node - 2 * Self.nodePadding
                let height = Self.size(node.name, strong, inner).height + Self.size(node.role, callout, inner).height
                    + (node.valueEur == nil ? 0 : Self.size("0", callout, inner).height) + (node.state.label == nil ? 0 : Self.size("0", state, inner).height)
                return .init(id: node.id, column: node.column, height: height + 16)
            },
            links: plan.links.map { link in
                // Measured in the weight of a selected link, so a selection moves nothing.
                let texts = [link.label, link.yearText] + (link.state.label.map { [$0] } ?? [])
                let sizes = texts.map { Self.size($0, state, widths.label - 8) }
                return .init(from: link.from, to: link.to, label: CGSize(width: (sizes.map(\.width).max() ?? 0) + 8, height: sizes.reduce(0) { $0 + $1.height } + 2))
            },
            width: width - 2)
    }

    /// The size of a text that wraps to at most two lines.
    private static func size(_ text: String, _ font: NSFont, _ width: CGFloat) -> CGSize {
        let line = ceil(font.ascender - font.descender + font.leading) + 1
        let box = (text as NSString).boundingRect(with: CGSize(width: width, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                  attributes: [.font: font])
        return CGSize(width: min(ceil(box.width) + 1, width), height: box.height > line * 1.5 ? 2 * line : line)
    }
}

extension FinancePlan {
    /// A link in words, for VoiceOver.
    func sentence(_ link: Link) -> String {
        "\(link.label) from \(name(link.from)) to \(name(link.to)), \(link.yearEur == nil ? "yearly amount unknown" : "\(link.yearText) per year")"
            + (link.count.map { ", \(sjelCount($0, "transfer"))" } ?? "") + ", \((link.state.label ?? "Active").lowercased())"
    }
}

extension FinancePlan.Node.State {
    /// Nil for the normal state.
    var label: String? {
        switch self {
        case .active: nil
        case .closing: "Closing"
        case .planned: "Planned"
        }
    }
}

extension FinancePlan.Link.State: CaseIterable {
    static let allCases: [Self] = [.active, .ending, .planned]

    /// Nil for the normal state.
    var label: String? {
        switch self {
        case .active: nil
        case .ending: "Ending"
        case .planned: "Planned"
        }
    }

    func stroke(_ width: CGFloat) -> StrokeStyle {
        switch self {
        case .active: StrokeStyle(lineWidth: width)
        case .ending: StrokeStyle(lineWidth: width, dash: [8 + width, 4 + width])
        case .planned: StrokeStyle(lineWidth: width, lineCap: .round, dash: [0.1, 2.5 * width + 1])
        }
    }
}

extension FinancePlan.Link {
    var yearText: String { yearEur.map { chartValue($0).map(FinanceFormat.whole) ?? euros($0) } ?? "Unknown sum" }

    /// Four steps by the amount per year.
    var lineWidth: CGFloat {
        switch chartValue(yearEur) ?? 0 {
        case ..<1_000: 1.5
        case ..<5_000: 2.5
        case ..<20_000: 4
        default: 6
        }
    }
}
