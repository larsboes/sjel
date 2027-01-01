import AppKit
import SjelKit
import SwiftUI

/// Turns places of the map into points of the view. `zoom` 1 shows the whole map.
struct StarMapViewport: Equatable {
    static let zoomRange: ClosedRange<CGFloat> = 1...12
    /// The map has no real width and height, so it may stretch to fill a wide window, up to this ratio.
    static let maxStretch: CGFloat = 2.4
    static let margin: CGFloat = 36

    var bounds: CGRect
    var size: CGSize
    var zoom: CGFloat = 1
    var pan: CGSize = .zero

    private var fit: CGSize {
        let width = max(size.width - 2 * Self.margin, 1) / max(bounds.width, 1)
        let height = max(size.height - 2 * Self.margin, 1) / max(bounds.height, 1)
        let least = min(width, height)
        return CGSize(width: min(width, least * Self.maxStretch), height: min(height, least * Self.maxStretch))
    }

    func point(_ place: CGPoint) -> CGPoint {
        CGPoint(x: size.width / 2 + pan.width + (place.x - bounds.midX) * fit.width * zoom,
                y: size.height / 2 + pan.height + (place.y - bounds.midY) * fit.height * zoom)
    }

    /// Zooms and keeps the place under `anchor` where it is.
    mutating func zoom(to value: CGFloat, around anchor: CGPoint) {
        let new = min(max(value, Self.zoomRange.lowerBound), Self.zoomRange.upperBound), factor = new / zoom
        let x = anchor.x - size.width / 2, y = anchor.y - size.height / 2
        pan = CGSize(width: x - (x - pan.width) * factor, height: y - (y - pan.height) * factor)
        zoom = new
        limitPan()
    }

    mutating func move(by delta: CGSize) {
        pan = CGSize(width: pan.width + delta.width, height: pan.height + delta.height)
        limitPan()
    }

    /// Moves the place to the middle, unless the view shows it already.
    mutating func reveal(_ place: CGPoint) {
        let point = point(place)
        guard !CGRect(origin: .zero, size: size).insetBy(dx: Self.margin, dy: Self.margin).contains(point) else { return }
        move(by: CGSize(width: size.width / 2 - point.x, height: size.height / 2 - point.y))
    }

    /// The middle of the view stays on the map.
    private mutating func limitPan() {
        let x = bounds.width * fit.width * zoom / 2, y = bounds.height * fit.height * zoom / 2
        pan = zoom == 1 ? .zero : CGSize(width: min(max(pan.width, -x), x), height: min(max(pan.height, -y), y))
    }
}

/// Holds the latest hover coordinates outside SwiftUI `@State` so moving the pointer over
/// empty space never triggers a 60–120 Hz Canvas redraw or accessibility-tree rebuild.
@MainActor
private final class StarMapPointerBox {
    var location: CGPoint?
}

/// Every repository as a dot. The colour says whether something uses it, the shape says what part I have in it.
struct StarMapView: View {
    let map: StarMap
    /// The repositories that the filter and the search keep. The others stay as faint dots, so the map does not jump.
    let shown: Set<Int>
    let selected: Int?
    let select: (Int?) -> Void

    @State private var viewport = StarMapViewport(bounds: .zero, size: .zero)
    @State private var hovered: Int?
    @State private var dragged: CGSize = .zero
    @State private var zoomStart: CGFloat?
    @State private var scrollMonitor: Any?
    @State private var pointerBox = StarMapPointerBox()
    @State private var tipPointer: CGPoint?
    @State private var sortedShown: [Int] = []
    @FocusState private var isFocused: Bool

    /// With this many repositories or fewer each one gets its name, at any zoom.
    private static let nameLimit = 40
    private static let namesFromZoom: CGFloat = 2.2
    private static let hitDistance: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            canvas
            HStack(alignment: .bottom) {
                legend
                Spacer(minLength: SjelSpacing.m)
                zoomButtons
            }
        }
    }

    private var canvas: some View {
        Canvas { context, _ in draw(in: context) }
            .accessibilityLabel("Map of \(sjelCount(shown.count, "repository"))")
            .accessibilityChildren {
                // Each button stands on its dot. A plain list would be much taller than the window and stretch it.
                ZStack {
                    ForEach(sortedShown, id: \.self) { index in
                        Button(map.repositories[index].name) { select(index) }
                            .accessibilityValue(Self.facts(map.repositories[index], group: map.group(of: index)?.title).joined(separator: ", "))
                            .frame(width: 20, height: 20)
                            .position(viewport.point(map.places[index]))
                    }
                }
            }
            .onChange(of: shown, initial: true) { _, next in sortedShown = next.sorted() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onGeometryChange(for: CGSize.self, of: \.size) { size in
                viewport = StarMapViewport(bounds: map.bounds, size: size, zoom: viewport.zoom, pan: viewport.pan)
            }
            .onChange(of: map.bounds) { _, bounds in viewport = StarMapViewport(bounds: bounds, size: viewport.size) }
            .onChange(of: selected) { _, index in
                if let index, map.places.indices.contains(index) { viewport.reveal(map.places[index]) }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    pointerBox.location = point
                    let next = hit(point)
                    if hovered != next { hovered = next }
                    if let next, next != selected {
                        tipPointer = point
                    } else if tipPointer != nil {
                        tipPointer = nil
                    }
                case .ended:
                    pointerBox.location = nil
                    if hovered != nil { hovered = nil }
                    if tipPointer != nil { tipPointer = nil }
                }
            }
            .gesture(SpatialTapGesture().onEnded { tap in
                isFocused = true
                select(hit(tap.location))
            })
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { drag in
                hovered = nil
                viewport.move(by: CGSize(width: drag.translation.width - dragged.width, height: drag.translation.height - dragged.height))
                dragged = drag.translation
            }.onEnded { _ in dragged = .zero })
            .simultaneousGesture(MagnifyGesture().onChanged { pinch in
                let start = zoomStart ?? viewport.zoom
                zoomStart = start
                viewport.zoom(to: start * pinch.magnification, around: pinch.startLocation)
            }.onEnded { _ in zoomStart = nil })
            .overlay(alignment: .topLeading) { tip }
            .clipShape(RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onMoveCommand(perform: moveSelection)
            .onExitCommand { select(nil) }
            .onAppear(perform: watchScrolling)
            .onDisappear {
                if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
                scrollMonitor = nil
            }
    }

    // MARK: - Drawing

    /// The tint only separates neighbours. The title names the group. Blue is left out, because it means "in use".
    private static let landTints: [Color] = [.green, .purple, .orange, .teal, .pink, .yellow, .indigo, .brown, .mint, .gray]

    private func draw(in context: GraphicsContext) {
        guard !map.places.isEmpty, viewport.size.width > 0 else { return }
        let points = map.places.map(viewport.point)
        let visible = CGRect(origin: .zero, size: viewport.size).insetBy(dx: -40, dy: -40)
        let detail = min(viewport.zoom.squareRoot(), 2.2)

        // Two soft concentric discs give a map-like area tint without a full-canvas Gaussian blur pass per frame.
        context.drawLayer { land in
            for (index, group) in map.groups.enumerated() {
                let tint = Self.landTints[index % Self.landTints.count]
                for member in group.members where visible.contains(points[member]) {
                    let point = points[member]
                    land.fill(Self.circle(point, radius: 21 * detail), with: .color(tint.opacity(0.06)))
                    land.fill(Self.circle(point, radius: 14 * detail), with: .color(tint.opacity(0.12)))
                }
            }
        }

        let focus = hovered ?? selected
        var near: Set<Int> = []
        // Draw links only for the hovered or selected repository so dense projects stay readable.
        if let focus {
            for link in map.links where link.a == focus || link.b == focus {
                near.formUnion([link.a, link.b])
                var line = Path()
                line.move(to: points[link.a])
                line.addLine(to: points[link.b])
                switch link.kind {
                case .usedTogether:
                    context.stroke(line, with: .color(.accentColor.opacity(0.6)), lineWidth: 1 + link.weight)
                case .alternative:
                    context.stroke(line, with: .color(.orange.opacity(0.85)), style: StrokeStyle(lineWidth: 1.8, dash: [6, 4]))
                case .similar:
                    context.stroke(line, with: .color(.primary.opacity(0.35)), style: StrokeStyle(lineWidth: 1 + 1.5 * link.weight, dash: [2, 3]))
                }
            }
        }

        for index in map.repositories.indices where visible.contains(points[index]) {
            let isClear = shown.contains(index) || near.contains(index) || index == selected
            var dot = context
            dot.opacity = isClear ? 1 : 0.18
            Self.mark(map.repositories[index], at: points[index], scale: detail, in: dot,
                      hasUrgentFinding: map.urgentFindingCount(for: index) > 0)
            if index == selected || index == hovered {
                context.stroke(Self.circle(points[index], radius: 9 * detail), with: .color(.primary), lineWidth: 2)
            }
        }
        drawNames(in: context, points: points, visible: visible, near: near, focus: focus, detail: detail)
    }

    /// The most important names first. Group titles avoid dots; labels stay clear of lines and other labels.
    private func drawNames(in context: GraphicsContext, points: [CGPoint], visible: CGRect, near: Set<Int>, focus: Int?, detail: CGFloat) {
        var taken: [CGRect] = []
        let canvasBounds = CGRect(origin: .zero, size: viewport.size).insetBy(dx: 6, dy: 6)
        let dotRadius = 7 * detail
        let dotBoxes: [CGRect] = map.repositories.indices.compactMap { index in
            let p = points[index]
            guard visible.contains(p) else { return nil }
            return CGRect(x: p.x - dotRadius, y: p.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)
        }

        @discardableResult
        func place(_ text: Text, at point: CGPoint, anchor: UnitPoint, pill: Bool = false, avoidDots: Bool = false) -> Bool {
            let resolved = context.resolve(text), size = resolved.measure(in: CGSize(width: 240, height: 48))
            var x = point.x - size.width * anchor.x
            var y = point.y - size.height * anchor.y
            x = min(max(x, canvasBounds.minX), max(canvasBounds.minX, canvasBounds.maxX - size.width))
            y = min(max(y, canvasBounds.minY), max(canvasBounds.minY, canvasBounds.maxY - size.height))
            let frame = CGRect(x: x, y: y, width: size.width, height: size.height)
            let padded = pill ? frame.insetBy(dx: -8, dy: -3) : frame.insetBy(dx: -6, dy: -2)
            if taken.contains(where: { $0.intersects(padded) }) { return false }
            if avoidDots && dotBoxes.contains(where: { $0.intersects(frame) }) { return false }
            taken.append(padded)
            if pill {
                let bg = Path(roundedRect: frame.insetBy(dx: -6, dy: -2), cornerRadius: 6, style: .continuous)
                context.fill(bg, with: .color(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
                context.draw(resolved, in: frame)
            } else {
                // Translucent backing avoids a per-label GPU shadow filter on every pan, zoom, and resize frame.
                let bg = Path(roundedRect: frame.insetBy(dx: -3, dy: -1), cornerRadius: 4, style: .continuous)
                context.fill(bg, with: .color(Color(nsColor: .windowBackgroundColor).opacity(0.78)))
                context.draw(resolved, in: frame)
            }
            return true
        }

        func name(_ index: Int, weight: Font.Weight = .regular, pill: Bool = false) {
            guard visible.contains(points[index]) else { return }
            let p = points[index]
            // Prefer the side opposite any connected neighbor so lines do not cross the label.
            var side: CGFloat = 1
            if let focus, index == focus || near.contains(index) {
                let otherPoints = (index == focus ? near.filter { $0 != focus }.map { points[$0] } : [points[focus]])
                if !otherPoints.isEmpty {
                    let avgX = otherPoints.reduce(0) { $0 + $1.x } / CGFloat(otherPoints.count)
                    side = avgX > p.x ? -1 : 1
                }
            }
            let offset = 9 * detail * side
            let anchor: UnitPoint = side > 0 ? .leading : .trailing
            let text = Text(map.repositories[index].shortName).font(.footnote.weight(weight)).foregroundStyle(.primary)
            if !place(text, at: CGPoint(x: p.x + offset, y: p.y), anchor: anchor, pill: pill) {
                // Try the opposite side if the preferred side is taken.
                place(text, at: CGPoint(x: p.x - offset, y: p.y), anchor: side > 0 ? .trailing : .leading, pill: pill)
            }
        }

        if let focus { name(focus, weight: .bold, pill: true) }
        for index in near.sorted() where index != focus { name(index, pill: true) }
        let showsNames = viewport.zoom >= Self.namesFromZoom || shown.count <= Self.nameLimit
        // Place group titles above their group and away from dots.
        if viewport.zoom < Self.namesFromZoom {
            for group in map.groups where !shown.isDisjoint(with: group.members) {
                let center = viewport.point(group.center)
                let memberPoints = group.members.map { points[$0] }
                let minY = memberPoints.map(\.y).min() ?? center.y
                let maxY = memberPoints.map(\.y).max() ?? center.y
                let minX = memberPoints.map(\.x).min() ?? center.x, maxX = memberPoints.map(\.x).max() ?? center.x
                // The whole title, or its first word where the space is small. Without space the group has no title until the map is larger.
                let titles = [group.title, group.title.components(separatedBy: " · ")[0]]
                let spots: [(CGPoint, UnitPoint)] = [
                    (CGPoint(x: center.x, y: minY - 9 * detail), .bottom), (CGPoint(x: center.x, y: maxY + 9 * detail), .top),
                    (CGPoint(x: minX, y: minY - 6 * detail), .bottomLeading), (CGPoint(x: maxX, y: minY - 6 * detail), .bottomTrailing),
                    (CGPoint(x: minX, y: maxY + 6 * detail), .topLeading), (CGPoint(x: maxX, y: maxY + 6 * detail), .topTrailing),
                    (CGPoint(x: maxX + 9 * detail, y: center.y), .leading), (CGPoint(x: minX - 9 * detail, y: center.y), .trailing),
                ]
                search: for title in titles {
                    let text = Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.primary)
                    for (spot, anchor) in spots where place(text, at: spot, anchor: anchor, pill: true, avoidDots: true) { break search }
                }
            }
        }
        if showsNames {
            let order = shown.sorted { a, b in
                let first = map.repositories[a], second = map.repositories[b]
                if first.isUsed != second.isUsed { return first.isUsed }
                let firstJudged = !first.verdict.isEmpty || !first.radar.isEmpty
                let secondJudged = !second.verdict.isEmpty || !second.radar.isEmpty
                if firstJudged != secondJudged { return firstJudged }
                return first.stars == second.stars ? a < b : first.stars > second.stars
            }
            for index in order where index != focus && !near.contains(index) { name(index) }
        }
    }

    private static func circle(_ center: CGPoint, radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
    }

    /// Circle: somebody else's. Square: mine. Diamond: forked. Triangle: contributed to.
    static func mark(_ repository: StarList.Repository, at point: CGPoint, scale: CGFloat, in context: GraphicsContext,
                     hasUrgentFinding: Bool = false) {
        let size = 5 * scale
        let shape: Path
        if repository.own {
            shape = Path(CGRect(x: point.x - size, y: point.y - size, width: 2 * size, height: 2 * size))
        } else if !repository.fork.isEmpty || repository.contributed != nil {
            let isFork = !repository.fork.isEmpty, reach = size * 1.35
            shape = Path { path in
                path.move(to: CGPoint(x: point.x, y: point.y - reach))
                path.addLine(to: CGPoint(x: point.x + reach, y: point.y + (isFork ? 0 : reach * 0.8)))
                if isFork { path.addLine(to: CGPoint(x: point.x, y: point.y + reach)) }
                path.addLine(to: CGPoint(x: point.x - reach, y: point.y + (isFork ? 0 : reach * 0.8)))
                path.closeSubpath()
            }
        } else {
            shape = circle(point, radius: 4 * scale)
        }
        // The ring keeps dots apart that touch.
        context.stroke(shape, with: .color(Color(nsColor: .windowBackgroundColor)), lineWidth: 2)
        // `SjelText.secondary` is solid. The system's secondary colour lets a line show through.
        context.fill(shape, with: repository.isUsed ? .color(.accentColor) : .style(SjelText.secondary))
        if hasUrgentFinding {
            let badgeCenter = CGPoint(x: point.x + 4.5 * scale, y: point.y - 4.5 * scale)
            let badgePath = circle(badgeCenter, radius: 2.6 * scale)
            context.stroke(badgePath, with: .color(Color(nsColor: .windowBackgroundColor)), lineWidth: 1.5)
            context.fill(badgePath, with: .color(.red))
        }
    }

    /// What the dot shows, as words.
    static func facts(_ repository: StarList.Repository, group: String? = nil) -> [String] {
        [group,
         repository.isUsed ? "in use" : nil,
         repository.verdict.isEmpty ? nil : repository.verdict,
         repository.own ? "mine" : nil,
         repository.fork.isEmpty ? nil : "forked",
         repository.contributed == nil ? nil : "contributed",
         repository.isStarred ? "starred" : nil].compactMap { $0 }
    }

    // MARK: - Pointer and keys

    /// The nearest repository that the filter keeps.
    private func hit(_ point: CGPoint) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for index in map.places.indices where shown.contains(index) || index == selected {
            let other = viewport.point(map.places[index]), distance = hypot(other.x - point.x, other.y - point.y)
            if distance < min(best?.distance ?? .infinity, Self.hitDistance) { best = (index, distance) }
        }
        return best?.index
    }

    private func moveSelection(_ direction: MoveCommandDirection) {
        guard let selected else { return select(shown.min()) }
        if let next = Self.next(from: selected, direction, places: map.places, among: shown) { select(next) }
    }

    /// The nearest repository in a direction. A sideways distance counts double.
    static func next(from index: Int, _ direction: MoveCommandDirection, places: [CGPoint], among shown: Set<Int>) -> Int? {
        let from = places[index]
        var best: (index: Int, cost: CGFloat)?
        for other in shown.sorted() where other != index {
            let dx = places[other].x - from.x, dy = places[other].y - from.y
            let (ahead, aside): (CGFloat, CGFloat) = switch direction {
            case .left: (-dx, abs(dy))
            case .right: (dx, abs(dy))
            case .up: (-dy, abs(dx))
            case .down: (dy, abs(dx))
            @unknown default: (0, 0)
            }
            guard ahead > 0, aside <= ahead * 1.5 else { continue }
            let cost = ahead + 2 * aside
            if cost < best?.cost ?? .infinity { best = (other, cost) }
        }
        return best?.index
    }

    /// Two fingers move the map. A mouse wheel, or two fingers with Command, zooms.
    private func watchScrolling() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard let pointer = pointerBox.location else { return event }
            if event.hasPreciseScrollingDeltas, !event.modifierFlags.contains(.command) {
                viewport.move(by: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
            } else {
                let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 100 : event.scrollingDeltaY / 10
                viewport.zoom(to: viewport.zoom * exp(step), around: pointer)
            }
            return nil
        }
    }

    // MARK: - Overlays

    @ViewBuilder
    private var tip: some View {
        if let hovered, hovered != selected, let pointer = tipPointer {
            let repository = map.repositories[hovered], facts = Self.facts(repository)
            VStack(alignment: .leading, spacing: 2) {
                Text(repository.name).font(.callout.weight(.semibold))
                if !repository.description.isEmpty { Text(repository.description).font(.callout).lineLimit(3) }
                if !facts.isEmpty { Text(facts.joined(separator: " · ")).font(.footnote).foregroundStyle(SjelText.secondary) }
            }
            .padding(SjelSpacing.s)
            .frame(width: 280, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous).strokeBorder(.secondary.opacity(0.4)) }
            // Beside the pointer, on the side with room.
            .offset(x: pointer.x + 300 > viewport.size.width ? pointer.x - 296 : pointer.x + 16,
                    y: min(pointer.y + 16, max(viewport.size.height - 110, 0)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var legend: some View {
        FinanceFlow(spacing: SjelSpacing.m) {
            legendItem("In use", "circle.fill", Color.accentColor)
            legendItem("Not in use", "circle.fill", SjelText.secondary)
            legendItem("Mine", "square.fill", SjelText.secondary)
            legendItem("Forked", "diamond.fill", SjelText.secondary)
            legendItem("Contributed", "triangle.fill", SjelText.secondary)
            legendLine("Used together", color: Color.accentColor, dashed: false)
            legendLine("Alternative", color: Color.orange, dashed: true)
            legendLine("Similar", color: SjelText.secondary, dashed: true)
        }
        .font(.footnote)
    }

    private func legendLine(_ title: String, color: some ShapeStyle, dashed: Bool) -> some View {
        HStack(spacing: SjelSpacing.xs) {
            if dashed {
                HStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule().fill(color).frame(width: 4, height: 2)
                    }
                }
                .accessibilityHidden(true)
            } else {
                Capsule().fill(color).frame(width: 16, height: 2.5).accessibilityHidden(true)
            }
            Text(title)
        }
        // Text that may wrap makes the legend, and with it the window, as high as one letter per line.
        .fixedSize()
    }

    private func legendItem(_ title: String, _ symbol: String, _ color: some ShapeStyle) -> some View {
        HStack(spacing: SjelSpacing.xs) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(title)
        }
        .fixedSize()
    }

    private var zoomButtons: some View {
        HStack(spacing: SjelSpacing.xs) {
            zoomButton("Zoom Out", "minus.magnifyingglass", key: "-") { zoom(by: 1 / 1.6) }.disabled(viewport.zoom <= 1)
            zoomButton("Zoom In", "plus.magnifyingglass", key: "+") { zoom(by: 1.6) }
            // ⌘0 opens Today, so Show All uses ⌘⌥0.
            zoomButton("Show All", "arrow.up.left.and.arrow.down.right", key: "0", modifiers: [.command, .option]) {
                viewport = StarMapViewport(bounds: map.bounds, size: viewport.size)
            }
            .disabled(viewport.zoom == 1)
        }
    }

    private func zoomButton(_ title: String, _ symbol: String, key: KeyEquivalent, modifiers: EventModifiers = .command, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action).labelStyle(.iconOnly).help(title).keyboardShortcut(key, modifiers: modifiers)
    }

    /// A selected repository stays in place while the buttons zoom.
    private func zoom(by factor: CGFloat) {
        let anchor = selected.map { viewport.point(map.places[$0]) } ?? CGPoint(x: viewport.size.width / 2, y: viewport.size.height / 2)
        viewport.zoom(to: viewport.zoom * factor, around: anchor)
    }
}
