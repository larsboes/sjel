import CoreGraphics

/// Places the account map. Nodes stand in columns. Between two columns is a gap with a lane for each link:
/// its label, or free space if the link only passes. A line bends only beside the lanes, so it crosses no node and no label.
struct FinanceMapLayout: Equatable {
    struct Node: Equatable {
        let id: String
        let column: Int
        let height: CGFloat
    }

    struct Link: Equatable {
        let from: String
        let to: String
        /// The size of the label text.
        let label: CGSize
    }

    /// A cubic curve.
    struct Curve: Equatable {
        let start, control1, control2, end: CGPoint

        /// Leaves and arrives level, and bends between the two.
        init(_ start: CGPoint, _ end: CGPoint) {
            let middle = (start.x + end.x) / 2
            self.start = start
            self.end = end
            control1 = CGPoint(x: middle, y: start.y)
            control2 = CGPoint(x: middle, y: end.y)
        }

        func point(at t: CGFloat) -> CGPoint {
            let u = 1 - t
            func mix(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d
            }
            return CGPoint(x: mix(start.x, control1.x, control2.x, end.x), y: mix(start.y, control1.y, control2.y, end.y))
        }
    }

    struct Route: Equatable {
        /// The position of the link in the input.
        let link: Int
        let label: CGRect
        /// In drawing order from the source to the target. It breaks at the label.
        let curves: [Curve]
        /// Where the arrow touches the target.
        let tip: CGPoint
        let pointsRight: Bool
    }

    /// The narrowest map with readable names.
    static let minNodeWidth: CGFloat = 120, maxNodeWidth: CGFloat = 200
    static let minLabelWidth: CGFloat = 92, maxLabelWidth: CGFloat = 150
    static let minBend: CGFloat = 30
    static let nodeSpacing: CGFloat = 20, laneSpacing: CGFloat = 10, passHeight: CGFloat = 14, portSpacing: CGFloat = 14

    private(set) var size = CGSize.zero
    private(set) var nodes: [String: CGRect] = [:]
    private(set) var routes: [Route] = []

    /// The width of the nodes and labels for a map in `width`. Labels wrap, so the caller measures them with it.
    static func widths(columns: Int, loops: Bool, width: CGFloat) -> (node: CGFloat, label: CGFloat, bend: CGFloat) {
        let gaps = CGFloat(max(0, columns - 1) + (loops ? 1 : 0)), columns = CGFloat(max(1, columns))
        let least = columns * minNodeWidth + gaps * (minLabelWidth + 2 * minBend)
        let growth = columns * (maxNodeWidth - minNodeWidth) + gaps * (maxLabelWidth - minLabelWidth)
        let share = min(max((width - least) / max(growth, 1), 0), 1)
        let node = minNodeWidth + share * (maxNodeWidth - minNodeWidth), label = minLabelWidth + share * (maxLabelWidth - minLabelWidth)
        let bend = gaps == 0 ? minBend : max(minBend, (width - columns * node - gaps * label) / gaps / 2)
        return (node, label, bend)
    }

    /// True when a link needs a gap behind the last column.
    static func loopsBehindLast(_ nodes: [Node], _ links: [Link]) -> Bool {
        let column = Dictionary(nodes.map { ($0.id, $0.column) }, uniquingKeysWith: { a, _ in a }), last = nodes.map(\.column).max()
        return links.contains { $0.from != $0.to && column[$0.from] != nil && column[$0.from] == last && column[$0.to] == last }
    }

    private enum Cell: Hashable { case node(String), pass(Int) }

    init(nodes input: [Node], links: [Link], width: CGFloat) {
        let used = Set(input.map(\.column)).sorted()
        guard !used.isEmpty else { return }
        let column = Dictionary(input.map { ($0.id, used.firstIndex(of: $0.column)!) }, uniquingKeysWith: { a, _ in a })
        let height = Dictionary(input.map { ($0.id, $0.height) }, uniquingKeysWith: { a, _ in a })
        let shown = links.indices.filter { links[$0].from != links[$0].to && column[links[$0].from] != nil && column[links[$0].to] != nil }
        let loops = Self.loopsBehindLast(input, links)
        let (nodeWidth, labelWidth, bend) = Self.widths(columns: used.count, loops: loops, width: width)

        /// The left and right end of a link. The left one is above in a loop within one column.
        struct Span { let left: String, right: String, low: Int, high: Int, forward: Bool }
        let spans = Dictionary(uniqueKeysWithValues: shown.map { index in
            let link = links[index], from = column[link.from]!, to = column[link.to]!
            return (index, from <= to ? Span(left: link.from, right: link.to, low: from, high: to, forward: true)
                                      : Span(left: link.to, right: link.from, low: to, high: from, forward: false))
        })

        // Cells of each column, in input order. A link over several columns gets a free lane in the columns between.
        var cells = used.map { value in input.filter { $0.column == value }.map { Cell.node($0.id) } }
        var chain: [Int: [Cell]] = [:]
        for index in shown {
            let span = spans[index]!
            var path = [Cell.node(span.left)]
            for between in (span.low + 1)..<max(span.low + 1, span.high) {
                cells[between].append(.pass(index))
                path.append(.pass(index))
            }
            chain[index] = path + [.node(span.right)]
        }
        /// The neighbours of a cell of column `at` in the next column, or in the one before.
        func neighbours(_ cell: Cell, at: Int, next: Bool) -> [Cell] {
            shown.compactMap { index in
                let span = spans[index]!, own = at - span.low, other = own + (next ? 1 : -1)
                guard span.low < span.high, let path = chain[index], path.indices.contains(own), path.indices.contains(other) else { return nil }
                return path[own] == cell ? path[other] : nil
            }
        }
        cells = Self.order(cells, neighbours: neighbours)

        // Every link has a lane in each gap that it crosses. The emptiest gap gets its label.
        let gapCount = used.count - 1 + (loops ? 1 : 0)
        var lanes = Array(repeating: [Int](), count: gapCount), labels = Array(repeating: 0, count: gapCount), labelGap: [Int: Int] = [:]
        for index in shown.sorted(by: { (spans[$0]!.high - spans[$0]!.low, $0) < (spans[$1]!.high - spans[$1]!.low, $1) }) {
            let span = spans[index]!, gaps = span.low..<max(span.low + 1, span.high)
            let best = gaps.min { (labels[$0], $0) < (labels[$1], $1) }!
            labelGap[index] = best
            labels[best] += 1
            for gap in gaps { lanes[gap].append(index) }
        }

        func cellHeight(_ cell: Cell) -> CGFloat {
            if case .node(let id) = cell { max(height[id] ?? 0, 24 + Self.portSpacing * CGFloat(shown.count { links[$0].from == id || links[$0].to == id } - 1)) }
            else { Self.passHeight }
        }
        func laneHeight(_ index: Int, _ gap: Int) -> CGFloat { labelGap[index] == gap ? links[index].label.height : Self.passHeight }
        func total(_ heights: [CGFloat], _ spacing: CGFloat) -> CGFloat { heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)) }
        let full = max(cells.map { total($0.map(cellHeight), Self.nodeSpacing) }.max() ?? 0,
                       lanes.indices.map { gap in total(lanes[gap].map { laneHeight($0, gap) }, Self.laneSpacing) }.max() ?? 0)

        // Pull each cell towards its neighbours, column by column, without changing the order.
        var middle: [Int: [Cell: CGFloat]] = [:]
        for (at, column) in cells.enumerated() {
            let heights = column.map(cellHeight)
            middle[at] = Dictionary(uniqueKeysWithValues: zip(column, Self.settle(heights.map { _ in full / 2 }, heights, Self.nodeSpacing, within: full)))
        }
        for round in 0..<8 {
            for at in round.isMultiple(of: 2) ? Array(cells.indices) : cells.indices.reversed() {
                let heights = cells[at].map(cellHeight)
                let wanted = cells[at].map { cell in
                    let near = neighbours(cell, at: at, next: false).compactMap { middle[at - 1]?[$0] }
                        + neighbours(cell, at: at, next: true).compactMap { middle[at + 1]?[$0] }
                    return near.isEmpty ? middle[at]![cell]! : near.reduce(0, +) / CGFloat(near.count)
                }
                middle[at] = Dictionary(uniqueKeysWithValues: zip(cells[at], Self.settle(wanted, heights, Self.nodeSpacing, within: full)))
            }
        }

        let step = nodeWidth + labelWidth + 2 * bend
        for (at, column) in cells.enumerated() {
            for case .node(let id) in column {
                let height = cellHeight(.node(id))
                nodes[id] = CGRect(x: CGFloat(at) * step, y: middle[at]![.node(id)]! - height / 2, width: nodeWidth, height: height)
            }
        }
        size = CGSize(width: CGFloat(used.count) * nodeWidth + CGFloat(gapCount) * (labelWidth + 2 * bend), height: full)

        // The lanes of a gap take the order of the places they connect.
        func ends(_ index: Int, _ gap: Int) -> (CGFloat, CGFloat) {
            let span = spans[index]!, path = chain[index]!
            if span.low == span.high { return (middle[gap]![path[0]]!, middle[gap]![path[path.count - 1]]!) }
            return (middle[gap]![path[gap - span.low]]!, middle[gap + 1]![path[gap - span.low + 1]]!)
        }
        var laneMiddle: [[Int: CGFloat]] = []
        for gap in lanes.indices {
            let sorted = lanes[gap].sorted {
                let a = ends($0, gap), b = ends($1, gap)
                return (a.0 + a.1, a.1, $0) < (b.0 + b.1, b.1, $1)
            }
            let heights = sorted.map { laneHeight($0, gap) }
            laneMiddle.append(Dictionary(uniqueKeysWithValues: zip(sorted, Self.settle(sorted.map { let e = ends($0, gap); return (e.0 + e.1) / 2 },
                                                                                      heights, Self.laneSpacing, within: full))))
        }

        /// Where each link leaves or enters the side of a node, spread around its middle in the order of the lanes.
        func ports(_ id: String, gap: Int, rightSide: Bool) -> [Int: CGFloat] {
            guard lanes.indices.contains(gap), let frame = nodes[id] else { return [:] }
            let own = lanes[gap].filter { index in
                let span = spans[index]!
                if span.low == span.high { return rightSide && (span.left == id || span.right == id) }
                return rightSide ? span.left == id && span.low == gap : span.right == id && span.high == gap + 1
            }.sorted { (laneMiddle[gap][$0]!, $0) < (laneMiddle[gap][$1]!, $1) }
            return Dictionary(uniqueKeysWithValues: own.enumerated().map { place, index in
                (index, frame.midY + (CGFloat(place) - CGFloat(own.count - 1) / 2) * Self.portSpacing)
            })
        }

        routes = shown.map { index in
            let span = spans[index]!, path = chain[index]!, text = links[index].label
            let textWidth = min(text.width, labelWidth)
            func left(_ gap: Int) -> CGFloat { CGFloat(gap) * step + nodeWidth + bend }
            let gap = labelGap[index]!, y = laneMiddle[gap][index]!
            if span.low == span.high {
                let start = ports(span.left, gap: gap, rightSide: true)[index]!, end = ports(span.right, gap: gap, rightSide: true)[index]!
                let edge = left(gap), side = left(gap) - bend, offset: CGFloat = start <= end ? -5 : 5
                return Route(link: index, label: CGRect(x: edge, y: y - text.height / 2, width: textWidth, height: text.height),
                             curves: [Curve(CGPoint(x: side, y: start), CGPoint(x: edge, y: y + offset)),
                                      Curve(CGPoint(x: edge, y: y - offset), CGPoint(x: side, y: end))],
                             tip: CGPoint(x: side, y: end), pointsRight: false)
            }
            let label = CGRect(x: left(gap) + (labelWidth - textWidth) / 2, y: y - text.height / 2, width: textWidth, height: text.height)
            var curves: [Curve] = []
            var pen = CGPoint(x: left(span.low) - bend, y: ports(span.left, gap: span.low, rightSide: true)[index]!)
            func line(to end: CGPoint) {
                if end != pen { curves.append(Curve(pen, end)) }
                pen = end
            }
            for at in span.low..<span.high {
                let lane = laneMiddle[at][index]!
                line(to: CGPoint(x: left(at), y: lane))
                if at == gap {
                    line(to: CGPoint(x: label.minX, y: lane))
                    pen.x = label.maxX
                }
                line(to: CGPoint(x: left(at) + labelWidth, y: lane))
                let next = left(at) + labelWidth + bend
                if at + 1 == span.high {
                    line(to: CGPoint(x: next, y: ports(span.right, gap: at, rightSide: false)[index]!))
                } else {
                    let pass = middle[at + 1]![path[at + 1 - span.low]]!
                    line(to: CGPoint(x: next, y: pass))
                    line(to: CGPoint(x: next + nodeWidth, y: pass))
                }
            }
            if !span.forward { curves = curves.reversed().map { Curve($0.end, $0.start) } }
            return Route(link: index, label: label, curves: curves, tip: curves.last!.end, pointsRight: span.forward)
        }
    }

    /// Sorts each column by the mean place of its neighbours and keeps the order with the fewest crossings.
    private static func order(_ start: [[Cell]], neighbours: (Cell, Int, Bool) -> [Cell]) -> [[Cell]] {
        func crossings(_ cells: [[Cell]]) -> Int {
            var count = 0
            for at in cells.indices.dropLast() {
                let place = Dictionary(uniqueKeysWithValues: cells[at + 1].enumerated().map { ($1, $0) })
                let ends = cells[at].enumerated().flatMap { from, cell in neighbours(cell, at, true).compactMap { place[$0].map { (from, $0) } } }
                for (i, a) in ends.enumerated() { count += ends[(i + 1)...].count { (a.0 - $0.0) * (a.1 - $0.1) < 0 } }
            }
            return count
        }
        var cells = start, best = start, fewest = crossings(start)
        for round in 0..<8 where fewest > 0 {
            let next = !round.isMultiple(of: 2)
            for at in next ? cells.indices.dropLast().reversed() : Array(cells.indices.dropFirst()) {
                let other = cells[next ? at + 1 : at - 1]
                let place = Dictionary(uniqueKeysWithValues: other.enumerated().map { ($1, (Double($0) + 0.5) / Double(other.count)) })
                let own = cells[at].enumerated().map { index, cell in
                    let near = neighbours(cell, at, next).compactMap { place[$0] }
                    return (cell, near.isEmpty ? (Double(index) + 0.5) / Double(cells[at].count) : near.reduce(0, +) / Double(near.count), index)
                }
                cells[at] = own.sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
            }
            let count = crossings(cells)
            if count < fewest { (best, fewest) = (cells, count) }
        }
        return best
    }

    /// Middles as near as possible to the wanted ones, in the same order, `spacing` apart and between 0 and `full`.
    static func settle(_ wanted: [CGFloat], _ heights: [CGFloat], _ spacing: CGFloat, within full: CGFloat) -> [CGFloat] {
        var offsets: [CGFloat] = [], used: CGFloat = 0
        for height in heights { offsets.append(used + height / 2); used += height + spacing }
        // Neighbours that want to overlap become one block at their mean.
        var blocks: [(sum: CGFloat, count: Int)] = []
        for (want, offset) in zip(wanted, offsets) {
            blocks.append((want - offset, 1))
            while blocks.count > 1, blocks[blocks.count - 2].sum / CGFloat(blocks[blocks.count - 2].count) > blocks[blocks.count - 1].sum / CGFloat(blocks[blocks.count - 1].count) {
                let last = blocks.removeLast()
                blocks[blocks.count - 1] = (blocks[blocks.count - 1].sum + last.sum, blocks[blocks.count - 1].count + last.count)
            }
        }
        let room = max(0, full - (used - spacing))
        let shifts = blocks.flatMap { Array(repeating: min(max($0.sum / CGFloat($0.count), 0), room), count: $0.count) }
        return zip(shifts, offsets).map(+)
    }
}
