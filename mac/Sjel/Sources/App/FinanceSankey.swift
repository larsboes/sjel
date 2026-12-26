import SjelKit
import SwiftUI

/// Places the bars and bands of a Sankey diagram: money in, all money, groups, parts.
struct FinanceSankeyLayout: Equatable {
    struct Bar: Equatable {
        enum Label { case left, right, above }

        let name: String
        let eur: String
        let color: FinanceColor
        let frame: CGRect
        let label: Label
    }

    /// A band of constant value between two bars. Its height shows the amount at both ends.
    struct Band: Equatable {
        let start: CGPoint
        let end: CGPoint
        let height: CGFloat
        let color: FinanceColor

        var path: Path {
            let middle = (start.x + end.x) / 2
            return Path { path in
                path.move(to: start)
                path.addCurve(to: end, control1: CGPoint(x: middle, y: start.y), control2: CGPoint(x: middle, y: end.y))
                path.addLine(to: CGPoint(x: end.x, y: end.y + height))
                path.addCurve(to: CGPoint(x: start.x, y: start.y + height), control1: CGPoint(x: middle, y: end.y + height),
                              control2: CGPoint(x: middle, y: start.y + height))
                path.closeSubpath()
            }
        }
    }

    static let barWidth: CGFloat = 10, labelWidth: CGFloat = 150, slot: CGFloat = 19, gap: CGFloat = 7
    /// The height of all money together.
    static let hubHeight: CGFloat = 300

    private(set) var bars: [Bar] = []
    private(set) var bands: [Band] = []
    private(set) var size = CGSize.zero

    init(period: FinanceFlows.Period, width: CGFloat) {
        func value(_ amount: String) -> CGFloat { CGFloat(max(0, chartValue(amount) ?? 0)) }
        let total = value(period.totalEur)
        guard total > 0 else { return }
        let scale = Self.hubHeight / total
        // A small amount still gets room for its text.
        func slot(_ amount: String) -> CGFloat { max(value(amount) * scale, Self.slot) }
        func column(_ amounts: [String]) -> CGFloat { amounts.reduce(0) { $0 + slot($1) + Self.gap } - Self.gap }

        // Each group takes at least the room of its parts, so the parts stay beside it and no band crosses.
        let groupSlots = period.outgoing.map { group in max(slot(group.eur), group.parts.isEmpty ? 0 : column(group.parts.map(\.eur))) }
        let right = groupSlots.reduce(0) { $0 + $1 + Self.gap } - Self.gap
        let height = max(Self.hubHeight + 2 * Self.slot, column(period.incoming.map(\.eur)), right)
        size = CGSize(width: width, height: height)

        let hasParts = period.outgoing.contains { !$0.parts.isEmpty }
        let inX = Self.labelWidth, partX = width - Self.labelWidth - Self.barWidth
        // Without parts the groups move to the right edge.
        let groupX = hasParts ? inX + (partX - inX) * 0.56 : partX
        let hubX = inX + (groupX - inX) * 0.5
        let hub = CGRect(x: hubX, y: (height - Self.hubHeight) / 2, width: Self.barWidth, height: Self.hubHeight)

        var y = (height - column(period.incoming.map(\.eur))) / 2, hubY = hub.minY
        for source in period.incoming {
            let bar = value(source.eur) * scale, room = slot(source.eur), color = Self.color(source.kind, source.name)
            let frame = CGRect(x: inX, y: y + (room - bar) / 2, width: Self.barWidth, height: bar)
            bars.append(Bar(name: source.name, eur: source.eur, color: color, frame: frame, label: .left))
            bands.append(Band(start: CGPoint(x: frame.maxX, y: frame.minY), end: CGPoint(x: hub.minX, y: hubY), height: bar, color: color))
            hubY += bar
            y += room + Self.gap
        }
        bars.append(Bar(name: "All money", eur: period.totalEur, color: .teal, frame: hub, label: .above))

        y = (height - right) / 2
        hubY = hub.minY
        for (group, room) in zip(period.outgoing, groupSlots) {
            let bar = value(group.eur) * scale, color = Self.color(group.kind, group.name)
            let frame = CGRect(x: groupX, y: y + (room - bar) / 2, width: Self.barWidth, height: bar)
            bars.append(Bar(name: group.name, eur: group.eur, color: color, frame: frame, label: .right))
            bands.append(Band(start: CGPoint(x: hub.maxX, y: hubY), end: CGPoint(x: frame.minX, y: frame.minY), height: bar, color: color))
            hubY += bar
            var partY = y + (room - (group.parts.isEmpty ? 0 : column(group.parts.map(\.eur)))) / 2, fromY = frame.minY
            for part in group.parts {
                let size = value(part.eur) * scale, partRoom = slot(part.eur)
                let end = CGRect(x: partX, y: partY + (partRoom - size) / 2, width: Self.barWidth, height: size)
                bars.append(Bar(name: part.name, eur: part.eur, color: color, frame: end, label: .right))
                bands.append(Band(start: CGPoint(x: frame.maxX, y: fromY), end: CGPoint(x: end.minX, y: end.minY), height: size, color: color))
                fromY += size
                partY += partRoom + Self.gap
            }
            y += room + Self.gap
        }
    }

    private static func color(_ kind: FinanceFlows.Kind, _ name: String) -> FinanceColor {
        if name == "Not categorized" { return .unknown }
        return switch kind {
        case .income: .teal
        case .refund: .tealLight
        case .savings: .violet
        case .invested: .tealMedium
        case .spending: .orange
        }
    }
}

struct FinanceFlowsSection: View {
    let flows: FinanceFlows
    let width: CGFloat
    @State private var selected: String?

    var body: some View {
        if let period = flows.periods.first(where: { $0.id == selected }) ?? flows.periods.first {
            HStack(alignment: .firstTextBaseline) {
                FinanceNote("\(fullDay(period.from)) to \(fullDay(period.to)). Transfers between your own accounts are left out.")
                Spacer()
                Picker("Period", selection: Binding { period.id } set: { selected = $0 }) {
                    ForEach(flows.periods) { Text($0.title).tag($0.id) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if period.incoming.isEmpty { FinanceNote("No money moved in this period.") } else { FinanceSankey(period: period, width: width) }
            if let pct = period.uncategorizedPct, let value = Double(pct), value >= 10 {
                FinanceGapList(texts: ["\(pct)% of the spending has no category yet, so the other groups are too small."])
            }
        } else {
            FinanceNote("No complete month in the ledger yet.")
        }
    }
}

struct FinanceSankey: View {
    let period: FinanceFlows.Period
    let width: CGFloat

    var body: some View {
        let layout = FinanceSankeyLayout(period: period, width: width), total = chartValue(period.totalEur) ?? 0
        ZStack(alignment: .topLeading) {
            ForEach(Array(layout.bands.enumerated()), id: \.offset) { _, band in band.path.fill(band.color.opacity(0.28)) }
                .accessibilityHidden(true)
            ForEach(Array(layout.bars.enumerated()), id: \.offset) { _, bar in
                RoundedRectangle(cornerRadius: 2).fill(bar.color).frame(width: bar.frame.width, height: max(1.5, bar.frame.height))
                    .offset(x: bar.frame.minX, y: bar.frame.minY).accessibilityHidden(true)
                label(bar, total)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Where the money came from and where it went")
    }

    private func label(_ bar: FinanceSankeyLayout.Bar, _ total: Double) -> some View {
        let amount = chartValue(bar.eur) ?? 0, room = FinanceSankeyLayout.labelWidth - 8, height = FinanceSankeyLayout.slot
        let (x, y, alignment): (CGFloat, CGFloat, Alignment) = switch bar.label {
        case .left: (bar.frame.minX - 6 - room, bar.frame.midY - height / 2, .trailing)
        case .right: (bar.frame.maxX + 6, bar.frame.midY - height / 2, .leading)
        case .above: (bar.frame.midX - room / 2, bar.frame.minY - height, .center)
        }
        return HStack(spacing: 5) {
            Text(bar.name).lineLimit(1)
            Text(FinanceFormat.whole(amount)).monospacedDigit().foregroundStyle(SjelText.secondary).fixedSize()
        }
        .font(.callout)
        .frame(width: room, height: height, alignment: alignment)
        .offset(x: x, y: y)
        .help("\(bar.name): \(euros(bar.eur)), \((total > 0 ? amount / total : 0).formatted(.percent.precision(.fractionLength(0)))) of all money")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(bar.name), \(euros(bar.eur))")
    }
}
