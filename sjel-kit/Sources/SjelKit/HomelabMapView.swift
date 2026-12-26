import SwiftUI

// The parts of the project map that the iPhone and the Mac share. Each app adds the way to its own pages.

public extension HomelabMap {
    /// Where the map starts.
    var mostLinkedProject: Node? {
        var counts = [Int](repeating: 0, count: nodes.count)
        for link in links { counts[link.from] += 1; counts[link.to] += 1 }
        let projects = nodes.indices.filter { nodes[$0].kind == .project }
        return (projects.max { counts[$0] < counts[$1] } ?? nodes.indices.first).map { nodes[$0] }
    }
}

public extension HomelabMap.Node {
    var symbol: String {
        switch kind {
        case .project: "folder.fill"
        case .mac: "laptopcomputer"
        case .technology: "wrench.and.screwdriver.fill"
        case .package: "shippingbox.fill"
        case .other: "circle.fill"
        }
    }

    var kindName: String {
        switch kind {
        case .project: "Project"
        case .mac: "This Mac"
        case .technology: "Tool"
        case .package: "Package"
        case .other: ""
        }
    }

    /// The ID without its kind, such as `own/app`.
    var name: String { id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? id }

    /// What it is, in a few words.
    var words: String {
        [detail.isEmpty ? kindName : detail, findings > 0 ? sjelCount(findings, "finding") : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

private extension HomelabMap.Neighbour {
    var words: String {
        [node.detail, version, node.findings > 0 ? sjelCount(node.findings, "finding") : "", inferred ? "not in a note" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// The node in the middle with up to eight neighbours in two columns. The lines are drawn, the nodes are buttons.
public struct HomelabMapCanvas: View {
    let middle: HomelabMap.Node
    let groups: [HomelabMap.NeighbourGroup]
    let move: (String) -> Void
    let showList: (() -> Void)?

    public init(middle: HomelabMap.Node, groups: [HomelabMap.NeighbourGroup], move: @escaping (String) -> Void, showList: (() -> Void)? = nil) {
        (self.middle, self.groups, self.move, self.showList) = (middle, groups, move, showList)
    }

    private static let most = 8

    /// Each group gets a place first, so that a long one does not hide the others.
    private var shown: [HomelabMap.Neighbour] {
        var found: [HomelabMap.Neighbour] = [], seen: Set<String> = [], rank = 0
        while found.count < Self.most, groups.contains(where: { $0.nodes.count > rank }) {
            for group in groups where group.nodes.count > rank && found.count < Self.most {
                if seen.insert(group.nodes[rank].id).inserted { found.append(group.nodes[rank]) }
            }
            rank += 1
        }
        return found
    }

    public var body: some View {
        let shown = shown, all = Set(groups.flatMap { $0.nodes.map(\.id) }).count
        VStack(spacing: SjelSpacing.s) {
            GeometryReader { frame in
                let size = frame.size
                ZStack {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, one in
                        MapLine(end: place(index, of: shown.count, in: size), start: CGPoint(x: size.width / 2, y: size.height / 2))
                            .stroke(Color.accentColor.opacity(one.inferred ? 0.3 : 0.55), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: one.inferred ? [3, 6] : []))
                            .transition(.opacity)
                    }
                    .accessibilityHidden(true)
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, one in
                        MapButton(node: one.node, isMiddle: false) { move(one.id) }
                            .frame(maxWidth: size.width * 0.44)
                            .position(place(index, of: shown.count, in: size))
                            .transition(.opacity)
                    }
                    MapButton(node: middle, isMiddle: true) {}
                        .frame(maxWidth: size.width * 0.7)
                        .position(x: size.width / 2, y: size.height / 2)
                        .id(middle.id)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            if all > shown.count, let showList {
                Button("\(all - shown.count) more in the list", action: showList).font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                    .accessibilityIdentifier("sjel.map.more")
            } else if all == 0 {
                Text("Nothing connects to it.").font(.subheadline).foregroundStyle(SjelText.secondary)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    /// Two columns, four rows at most. An even number of rows leaves the middle free, so an odd one gets an empty row there.
    private func place(_ index: Int, of count: Int, in size: CGSize) -> CGPoint {
        let left = index.isMultiple(of: 2), rows = (count + (left ? 1 : 0)) / 2, slots = rows + (rows.isMultiple(of: 2) ? 0 : 1)
        var row = index / 2
        // One neighbour stands above, three keep the row below the middle free of the first ones.
        if slots != rows, !left { row += slots - rows }
        let y = (Double(row) + 0.5) / Double(max(slots, 2)), isOuter = row == 0 || row == slots - 1
        let inset = isOuter ? 0.29 : 0.24
        return CGPoint(x: size.width * (left ? inset : 1 - inset), y: size.height * y)
    }
}

/// A soft curve that moves with its ends.
private struct MapLine: Shape {
    var end: CGPoint
    let start: CGPoint
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(end.x, end.y) }
        set { end = CGPoint(x: newValue.first, y: newValue.second) }
    }

    func path(in _: CGRect) -> Path {
        Path {
            $0.move(to: start)
            $0.addQuadCurve(to: end, control: CGPoint(x: start.x + (end.x - start.x) * 0.15, y: start.y + (end.y - start.y) * 0.75))
        }
    }
}

private struct MapButton: View {
    let node: HomelabMap.Node
    let isMiddle: Bool
    let action: () -> Void

    var body: some View {
        if isMiddle {
            // Opaque below the tint, so that the lines end at its edge.
            label.background(Color.accentColor.opacity(0.22), in: .capsule).background(SjelSurface.canvas, in: .capsule).overlay { Capsule().strokeBorder(Color.accentColor, lineWidth: 2) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(node.label), \(node.kindName), in the middle")
                .accessibilityIdentifier("sjel.map.middle")
        } else {
            // Opaque below the translucent tile too.
            Button(action: action) {
                label.sjelTileSurface().background(SjelSurface.canvas, in: .rect(cornerRadius: SjelRadius.tile, style: .continuous)).contentShape(.capsule)
            }
                .buttonStyle(SjelPress())
                .accessibilityLabel([node.label, node.kindName, node.findings > 0 ? sjelCount(node.findings, "finding") : ""].filter { !$0.isEmpty }.joined(separator: ", "))
                .accessibilityIdentifier("sjel.map.node.\(node.id)")
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            Image(systemName: node.findings > 0 ? "exclamationmark.triangle.fill" : node.symbol).imageScale(.small)
                .foregroundStyle(node.findings > 0 ? Color.orange : .accentColor)
            Text(node.label.split(separator: "/").last.map(String.init) ?? node.label).lineLimit(1).truncationMode(.middle)
        }
        .font(isMiddle ? .headline : .subheadline.weight(.medium)).foregroundStyle(.primary)
        .padding(.horizontal, 14).frame(minHeight: 44)
    }
}

/// The links of the node in the middle in words, one group below the other.
public struct HomelabMapGroups: View {
    let groups: [HomelabMap.NeighbourGroup]
    let move: (String) -> Void

    public init(_ groups: [HomelabMap.NeighbourGroup], move: @escaping (String) -> Void) { (self.groups, self.move) = (groups, move) }

    public var body: some View {
        ForEach(groups) { group in
            SjelGroup(group.title) {
                ForEach(group.nodes.prefix(40)) { one in
                    Button { move(one.id) } label: { SjelGroupRow(one.node.label, detail: one.words, systemImage: one.node.symbol) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("sjel.map.row.\(one.id)")
                }
            }
        }
    }
}

/// The nodes that match a text. Without a text it offers the projects.
public struct HomelabMapResults: View {
    let map: HomelabMap
    let search: String
    let choose: (String) -> Void

    public init(map: HomelabMap, search: String, choose: @escaping (String) -> Void) { (self.map, self.search, self.choose) = (map, search, choose) }

    public var body: some View {
        let found = search.contains { !$0.isWhitespace } ? map.search(search, limit: 30).nodes : map.nodes.filter { $0.kind == .project }
        if found.isEmpty {
            ContentUnavailableView.search(text: search)
        } else {
            SjelGroup {
                ForEach(found) { node in
                    Button { choose(node.id) } label: { SjelGroupRow(node.label, detail: node.detail, systemImage: node.symbol) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("sjel.map.found.\(node.id)")
                }
            }
        }
    }
}
