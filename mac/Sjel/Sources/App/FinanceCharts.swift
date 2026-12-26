import Charts
import SjelKit
import SwiftUI

/// The fills of the Finance charts. They are fixed, because an accent from System Settings could match another series.
/// Text never uses them.
enum FinanceColor: ShapeStyle, CaseIterable, Sendable {
    /// The first series: Sjel's accent hue.
    case teal
    case orange, violet, pink
    /// Three steps of teal, for kinds of money from hard to easy to spend.
    case tealStrong, tealMedium, tealLight
    /// Money without a category.
    case unknown
    /// The empty part of a bar.
    case track

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let dark = environment.colorScheme == .dark
        let hex: UInt32 = switch self {
        case .teal: dark ? 0x3FAEB2 : 0x0B6E75
        case .orange: dark ? 0xE76624 : 0xD0661A
        case .violet: dark ? 0x9887EF : 0x7A5FD0
        case .pink: dark ? 0xE24D8B : 0xE06A9C
        case .tealStrong: dark ? 0x6FD6D8 : 0x0B6E75
        case .tealMedium: dark ? 0x4AA9AC : 0x3F969C
        case .tealLight: dark ? 0x2F7D81 : 0x7DBFC3
        case .unknown: dark ? 0x8E8E96 : 0x8A8A92
        case .track: dark ? 0x3E3E43 : 0xE8E8EC
        }
        return Color.Resolved(red: Float(hex >> 16 & 0xFF) / 255, green: Float(hex >> 8 & 0xFF) / 255, blue: Float(hex & 0xFF) / 255)
    }

    /// Banks in the order of the command. More banks than colours share the last one, so a chart must join them first.
    static let banks: [FinanceColor] = [.teal, .orange, .violet, .pink]
}

/// An amount as a length for a chart. Text always uses the string of the command.
func chartValue(_ amount: String?) -> Double? { amount.flatMap(Double.init) }

extension FinanceFormat {
    /// A label on an axis: whole euros, short from 10,000.
    static func axis(_ value: Double) -> String {
        let style = FloatingPointFormatStyle<Double>.Currency(code: "EUR")
        return abs(value) >= 10_000 ? value.formatted(style.notation(.compactName).precision(.fractionLength(0...1)))
                                    : value.formatted(style.precision(.fractionLength(0)))
    }

    /// Without cents, for a label on a bar.
    static func whole(_ value: Double) -> String { value.formatted(.currency(code: "EUR").precision(.fractionLength(0))) }
}

/// Euro labels and quiet lines on the value axis.
func financeEuroAxis() -> some AxisContent {
    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
        AxisGridLine().foregroundStyle(FinanceColor.track)
        AxisValueLabel {
            if let amount = value.as(Double.self) { Text(FinanceFormat.axis(amount)).font(.callout).foregroundStyle(SjelText.secondary) }
        }
    }
}

struct FinanceLegend: View {
    let items: [(name: String, color: FinanceColor)]

    var body: some View {
        FinanceFlow(spacing: SjelSpacing.l) {
            ForEach(items, id: \.name) { item in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3).fill(item.color).frame(width: 10, height: 10)
                    Text(item.name).font(.callout).foregroundStyle(SjelText.secondary)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Items from left to right that wrap to the next line.
struct FinanceFlow: Layout {
    var spacing: CGFloat = SjelSpacing.s
    var lineSpacing: CGFloat = SjelSpacing.xs

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let places = places(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, places(subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: .init(place.size))
        }
    }

    private func places(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        return subviews.map { view in
            let size = view.sizeThatFits(.init(width: width, height: nil))
            if x > 0, x + size.width > width + 0.5 { (x, y, line) = (0, y + line + lineSpacing, 0) }
            defer { x += size.width + spacing; line = max(line, size.height) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}

/// A horizontal bar of one or more parts on a shared scale.
struct FinanceBar: View {
    struct Part { let value: Double, color: FinanceColor }

    let parts: [Part]
    /// The value of the full width.
    let maximum: Double
    var height: CGFloat = 10
    /// Shows the empty rest, for a part of a whole.
    var showsTrack = false

    var body: some View {
        GeometryReader { space in
            let shown = parts.filter { $0.value > 0 }
            HStack(spacing: 2) {
                ForEach(Array(shown.enumerated()), id: \.offset) { index, part in
                    let last = index == shown.count - 1
                    UnevenRoundedRectangle(bottomTrailingRadius: last ? 4 : 0, topTrailingRadius: last ? 4 : 0)
                        .fill(part.color)
                        .frame(width: max(2, space.size.width * min(part.value / max(maximum, .leastNonzeroMagnitude), 1) - (last ? 0 : 2)))
                }
            }
            .frame(width: space.size.width, height: height, alignment: .leading)
            .background(alignment: .leading) {
                if showsTrack { UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4).fill(FinanceColor.track) }
            }
            .clipped()
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Income and spending of each month, side by side. Months without rows stay empty.
struct FinanceMonthsChart: View {
    let months: [FinanceOverview.Month]
    var height: CGFloat = 220
    @State private var selected: String?

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            FinanceLegend(items: [("Income", .teal), ("Spending", .orange)])
            Chart {
                ForEach(months, id: \.month) { month in
                    if month.rows > 0 {
                        bar(month, "Income", month.income, .teal)
                        bar(month, "Spending", month.spending, .orange)
                    }
                }
                if let month = months.first(where: { $0.month == selected }) {
                    RuleMark(x: .value("Month", month.month)).foregroundStyle(FinanceColor.track).zIndex(-1)
                        .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) { detail(month) }
                }
            }
            .chartXScale(domain: months.map(\.month))
            .chartXAxis {
                AxisMarks(preset: .aligned) { value in
                    AxisValueLabel(centered: true) {
                        if let key = value.as(String.self) {
                            Text(FinanceFormat.month(key, .dateTime.month(.abbreviated))).font(.callout).foregroundStyle(SjelText.secondary)
                        }
                    }
                }
            }
            .chartYAxis { financeEuroAxis() }
            .chartXSelection(value: $selected)
            .frame(height: height)
            .accessibilityLabel("Income and spending per month")
        }
    }

    private func bar(_ month: FinanceOverview.Month, _ series: String, _ amount: String, _ color: FinanceColor) -> some ChartContent {
        BarMark(x: .value("Month", month.month), y: .value("Euros", chartValue(amount) ?? 0), width: .ratio(0.7))
            .position(by: .value("Series", series))
            .foregroundStyle(color)
            .cornerRadius(3)
            .accessibilityLabel("\(FinanceFormat.month(month.month, .dateTime.month(.wide).year())), \(series)")
            .accessibilityValue(euros(amount))
    }

    private func detail(_ month: FinanceOverview.Month) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(FinanceFormat.month(month.month, .dateTime.month(.wide).year())).fontWeight(.semibold)
            if month.rows == 0 { Text("No rows") } else {
                Text("Income \(euros(month.income))")
                Text("Spending \(euros(month.spending))")
            }
        }
        .font(.callout.monospacedDigit())
        .padding(SjelSpacing.s)
        .background(SjelSurface.card, in: RoundedRectangle(cornerRadius: SjelRadius.inset))
        .overlay(RoundedRectangle(cornerRadius: SjelRadius.inset).strokeBorder(SjelSurface.border))
    }
}
