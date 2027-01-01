import SjelKit
import SwiftUI

/// Places one technology with its neighbours and its projects. The same input always gives the same places.
/// The technology stands between two columns. In a narrow view it stands above them.
/// Each line ends at the inner side of a column, so it crosses no node.
struct StackGraphLayout: Equatable {
    enum Node: Hashable { case center, neighbor(Int), project(Int) }
    enum Direction { case up, down, left, right }

    /// A curve from the technology to a node.
    struct Edge: Equatable {
        let node: Node
        let start, control1, control2, end: CGPoint
    }

    static let nodeHeight: CGFloat = 44, spacing: CGFloat = 8, headingHeight: CGFloat = 24
    static let maxNodeWidth: CGFloat = 220, minNodeWidth: CGFloat = 130, minGap: CGFloat = 40

    let size: CGSize
    /// The technology first, then the neighbours, then the projects.
    let nodes: [Node]
    let frames: [Node: CGRect]
    let edges: [Edge]
    /// The places of the column headings. Nil for an empty column.
    let neighborHeading: CGRect?
    let projectHeading: CGRect?

    init(neighbors: Int, projects: Int, width: CGFloat) {
        let isWide = width >= 3 * Self.minNodeWidth + 2 * Self.minGap
        let columns: CGFloat = isWide ? 3 : 2
        let nodeWidth = min(Self.maxNodeWidth, max(0, (width - (columns - 1) * Self.minGap) / columns))
        let step = Self.nodeHeight + Self.spacing
        func nodesHeight(_ count: Int) -> CGFloat { max(0, CGFloat(count) * step - Self.spacing) }
        let tallest = nodesHeight(max(neighbors, projects, isWide ? 1 : 0))

        // The gap grows with the view, up to a width that keeps the lines short.
        let used = min(width, columns * nodeWidth + (columns - 1) * Self.minGap * 3)
        let left = (width - used) / 2, right = left + used - nodeWidth
        let centerWidth = isWide ? nodeWidth : min(width, Self.maxNodeWidth)
        let headingTop = isWide ? 0 : Self.nodeHeight + Self.minGap
        let top = headingTop + Self.headingHeight
        let center = CGRect(x: (width - centerWidth) / 2, y: isWide ? top + (tallest - Self.nodeHeight) / 2 : 0,
                            width: centerWidth, height: Self.nodeHeight)

        var nodes: [Node] = [.center], frames: [Node: CGRect] = [.center: center], edges: [Edge] = []
        func place(_ count: Int, x: CGFloat, isLeft: Bool, node: (Int) -> Node) -> CGRect? {
            guard count > 0 else { return nil }
            // In a wide view a short column stands beside the technology, not at the top.
            let first = isWide ? top + (tallest - nodesHeight(count)) / 2 : top
            for index in 0..<count {
                let frame = CGRect(x: x, y: first + CGFloat(index) * step, width: nodeWidth, height: Self.nodeHeight)
                nodes.append(node(index))
                frames[node(index)] = frame
                let end = CGPoint(x: isLeft ? frame.maxX : frame.minX, y: frame.midY)
                if isWide {
                    let start = CGPoint(x: isLeft ? center.minX : center.maxX, y: center.midY), middle = (start.x + end.x) / 2
                    edges.append(Edge(node: node(index), start: start, control1: CGPoint(x: middle, y: start.y),
                                      control2: CGPoint(x: middle, y: end.y), end: end))
                } else {
                    // Down the free space between the columns, then to the side.
                    let start = CGPoint(x: center.midX, y: center.maxY), corner = CGPoint(x: start.x, y: end.y)
                    edges.append(Edge(node: node(index), start: start, control1: corner, control2: corner, end: end))
                }
            }
            return CGRect(x: x, y: first - Self.headingHeight, width: nodeWidth, height: Self.headingHeight)
        }
        neighborHeading = place(neighbors, x: left, isLeft: true) { .neighbor($0) }
        projectHeading = place(projects, x: right, isLeft: false) { .project($0) }
        size = CGSize(width: width, height: neighbors + projects == 0 && !isWide ? Self.nodeHeight : top + tallest)
        self.nodes = nodes
        self.frames = frames
        self.edges = edges
    }

    /// The next node for an arrow key: along a column, or the nearest one of the next column.
    func node(from node: Node, _ direction: Direction) -> Node? {
        guard let from = frames[node] else { return nil }
        var best: (node: Node, cost: CGFloat)?
        for other in nodes where other != node {
            guard let frame = frames[other] else { continue }
            let x = abs(frame.midX - from.midX), y = abs(frame.midY - from.midY)
            let sharesColumn = frame.minX < from.maxX && from.minX < frame.maxX
            let isAhead = switch direction {
            case .up: sharesColumn && frame.maxY <= from.minY
            case .down: sharesColumn && frame.minY >= from.maxY
            case .left: frame.maxX <= from.minX
            case .right: frame.minX >= from.maxX
            }
            // The next column comes before a far one, whatever the height.
            let cost = direction == .left || direction == .right ? x * 1000 + y : y * 1000 + x
            if isAhead, cost < best?.cost ?? .infinity { best = (other, cost) }
        }
        return best?.node
    }
}

/// The neighbours and projects of one technology as a picture. The list and the inspector give the same as text.
struct StackGraph: View {
    let technology: TechnologyStack.Technology
    let neighbors: [TechnologyStack.Reference]
    let stack: TechnologyStack
    let open: (SjelRoute) -> Void
    @State private var width: CGFloat = 0
    @FocusState private var focused: StackGraphLayout.Node?

    var body: some View {
        let layout = StackGraphLayout(neighbors: neighbors.count, projects: technology.projects.count, width: width)
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            ZStack(alignment: .topLeading) {
                if width > 0 {
                    lines(layout)
                    heading("Connects to", at: layout.neighborHeading)
                    heading("Used in projects", at: layout.projectHeading)
                    // VoiceOver and the Tab key follow this order.
                    ForEach(layout.nodes, id: \.self) { node in
                        if let frame = layout.frames[node] { button(node, frame: frame, layout: layout) }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: layout.size.height, alignment: .topLeading)
            .onGeometryChange(for: CGFloat.self) { ($0.size.width / 16).rounded(.down) * 16 } action: { width = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Graph of \(technology.name)")
            if let note { Text(note).font(.callout).foregroundStyle(SjelText.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private var note: String? {
        if neighbors.isEmpty && technology.projects.isEmpty { return "The notes name no connection, and no manifest in ~/Developer declares it." }
        return neighbors.contains(where: \.inferred) ? "A dashed line is a connection that no note states." : nil
    }

    private func lines(_ layout: StackGraphLayout) -> some View {
        ForEach(layout.edges, id: \.node) { edge in
            Path { path in
                path.move(to: edge.start)
                path.addCurve(to: edge.end, control1: edge.control1, control2: edge.control2)
            }
            .stroke(.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: isInferred(edge.node) ? [5, 4] : []))
        }
        .accessibilityHidden(true)
    }

    private func isInferred(_ node: StackGraphLayout.Node) -> Bool {
        guard case .neighbor(let index) = node else { return false }
        return neighbors[index].inferred
    }

    @ViewBuilder
    private func heading(_ title: String, at frame: CGRect?) -> some View {
        if let frame {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(SjelText.secondary).lineLimit(1)
                .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                .offset(x: frame.minX, y: frame.minY)
        }
    }

    private struct Label {
        let title: String
        let detail: String
        let symbol: String
        let role: String
        let hint: String
        var technology: TechnologyStack.Technology?
    }

    private func label(_ node: StackGraphLayout.Node) -> Label {
        switch node {
        case .center:
            return Label(title: technology.name, detail: technology.use, symbol: "square.stack.3d.up", role: "selected technology", hint: "", technology: technology)
        case .neighbor(let index):
            let neighbor = neighbors[index], other = stack.technology(neighbor.name)
            return Label(title: neighbor.name, detail: other?.use ?? "", symbol: "link", role: neighbor.inferred ? "inferred connection" : "connected technology",
                         hint: other == nil ? "" : "Selects this technology", technology: other)
        case .project(let index):
            let project = technology.projects[index]
            return Label(title: project.name, detail: project.versions(of: technology.packages), symbol: "folder", role: "project", hint: "Opens the project")
        }
    }

    private func button(_ node: StackGraphLayout.Node, frame: CGRect, layout: StackGraphLayout) -> some View {
        let label = label(node), count = label.technology?.findings.count ?? 0
        let shape = RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous)
        return Button { activate(node) } label: {
            HStack(spacing: SjelSpacing.s) {
                Image(systemName: count > 0 ? "exclamationmark.shield" : label.symbol)
                    .foregroundStyle(count > 0 ? (label.technology?.hasUrgentFinding == true ? Color.red : .orange) : .secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 0) {
                    // The end of a project path says which one it is.
                    Text(label.title).fontWeight(.medium).truncationMode(label.role == "project" ? .head : .tail)
                    if !label.detail.isEmpty { Text(label.detail).font(.footnote).foregroundStyle(SjelText.secondary) }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SjelSpacing.s)
            .frame(width: frame.width, height: frame.height)
            .background(node == .center ? Color.accentColor.opacity(0.18) : .clear, in: shape)
            .overlay { shape.strokeBorder(node == .center ? Color.accentColor : .secondary.opacity(0.4)) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help([label.title, label.detail].filter { !$0.isEmpty }.joined(separator: ": "))
        .accessibilityLabel([label.title, label.role, label.detail, count > 0 ? sjelCount(count, "finding") : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityHint(label.hint)
        // With `.edit`, Tab reaches the nodes also when Keyboard Navigation is off in System Settings.
        .focusable(interactions: .edit)
        .focused($focused, equals: node)
        .onKeyPress(.return) { activate(node); return .handled }
        .onKeyPress(.space) { activate(node); return .handled }
        .onMoveCommand { move in
            let direction: StackGraphLayout.Direction? = switch move {
            case .up: .up
            case .down: .down
            case .left: .left
            case .right: .right
            @unknown default: nil
            }
            if let direction, let next = layout.node(from: node, direction) { focused = next }
        }
        .offset(x: frame.minX, y: frame.minY)
    }

    private func activate(_ node: StackGraphLayout.Node) {
        switch node {
        case .center: break
        case .neighbor(let index):
            guard stack.technology(neighbors[index].name) != nil else { return }
            // The neighbour becomes the new middle, so the focus follows it.
            focused = .center
            open(.technology(neighbors[index].name))
        case .project(let index): open(.project(technology.projects[index].name))
        }
    }
}
