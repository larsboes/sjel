import SwiftUI

/// The packing list of a homelab trip, in the order of the plan. The homelab owns the ticks, and Sjel only reads them.
/// It is not the list in **Gear → Packing**, which stays on the devices.
public struct TripPacking: Equatable, Sendable {
    public struct Line: Identifiable, Equatable, Sendable {
        public let id: String
        /// The ID of the item record. Nil for a free text.
        public let itemID: String?
        public let name: String
        public let count: Int
        public let isPacked: Bool
        /// Empty for a free text, and for an item without a bag.
        public let bag: String

        var text: String { count > 1 ? "\(count) × \(name)" : name }
    }

    public struct Bag: Identifiable, Equatable, Sendable {
        public let title: String
        public let lines: [Line]
        public var id: String { title }
        public var packed: Int { lines.count(where: \.isPacked) }
    }

    public let lines: [Line]
    public var packed: Int { lines.count(where: \.isPacked) }
    public var isDone: Bool { packed == lines.count }

    /// The names and the order of `BAGS` in `web/src/lib/trips/packing.ts`.
    private static let known = [("wearing", "Wearing"), ("carry-on", "Carry-on"), ("main", "Main bag"), ("checked", "Checked bag")]

    public var bags: [Bag] {
        let groups = Dictionary(grouping: lines, by: \.bag)
        let other = groups.keys.filter { key in !key.isEmpty && !Self.known.contains { $0.0 == key } }.sorted()
            .map { ($0, $0.prefix(1).uppercased() + $0.dropFirst()) }
        return (Self.known + other + [("", "No bag yet")]).compactMap { key, title in groups[key].map { Bag(title: title, lines: $0) } }
    }
}

/// "9 of 14 packed" on one line. It opens to the bags with what is still open, and each bag shows its packed lines on demand.
public struct TripPackingGroup: View {
    let packing: TripPacking
    @State private var isOpen: Bool
    @State private var showsPacked = false

    public init(_ packing: TripPacking, isOpen: Bool = false) {
        self.packing = packing
        _isOpen = State(initialValue: isOpen)
    }

    public var body: some View {
        SjelGroup {
            Button { isOpen.toggle() } label: {
                HStack(spacing: SjelSpacing.s) {
                    SjelGroupLine(packing.isDone ? "Everything is packed" : "\(packing.packed) of \(packing.lines.count) packed", systemImage: packing.isDone ? "checkmark.circle" : "bag")
                    SjelFold(isOpen: isOpen)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isOpen ? "Hides the packing list" : "Shows the packing list")
            .accessibilityIdentifier("sjel.trip.packing")
            if isOpen {
                ForEach(packing.bags) { bag in
                    let lines = bag.lines.filter { showsPacked || packing.isDone || !$0.isPacked }
                    if !lines.isEmpty {
                        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                            Text(bag.title).font(.subheadline.weight(.semibold)).foregroundStyle(SjelText.secondary).accessibilityAddTraits(.isHeader)
                            ForEach(lines) { line in
                                Label(line.text, systemImage: line.isPacked ? "checkmark" : "circle.dotted")
                                    .foregroundStyle(line.isPacked ? AnyShapeStyle(SjelText.secondary) : AnyShapeStyle(.primary))
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel("\(line.text), \(line.isPacked ? "packed" : "not packed")")
                            }
                        }
                        .padding(.vertical, SjelSpacing.xs)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if packing.packed > 0, !packing.isDone {
                    Button(showsPacked ? "Hide packed" : "Show \(packing.packed) packed") { showsPacked.toggle() }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("sjel.trip.packing.packed")
                }
            }
        }
    }
}
