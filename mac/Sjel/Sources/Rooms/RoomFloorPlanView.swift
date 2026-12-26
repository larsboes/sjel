#if canImport(RoomsKit)
import RoomsKit
#endif
import Spatial
import SjelKit
import SwiftUI

/// Interactive 2D top-down architectural floor plan rendered from `RoomGeometry`.
/// Supports dragging the active furniture `PlacementPreviewBox` in real room metres
/// and clicking scanned furniture footprints to highlight them in both 2D and 3D.
struct RoomFloorPlanView: View {
    let room: RoomGeometry
    let objects: [ScanObject]
    var placementPreview: PlacementPreviewBox? = nil
    var additionalPlacements: [PlacementPreviewBox] = []
    var highlightedObjectID: String? = nil
    @Binding var placementOffsetX: Double
    @Binding var placementOffsetZ: Double
    var onSelectObject: ((ScanObject?) -> Void)? = nil

    @State private var dragStartOffset: (x: Double, z: Double)?

    private let padding: CGFloat = 38

    var body: some View {
        GeometryReader { geo in
            let transform = Self.makeTransform(room: room, canvasSize: geo.size, padding: padding)

            ZStack {
                Canvas { context, size in
                    drawGrid(in: &context, size: size, transform: transform)
                    drawRoomEnvelope(in: &context, transform: transform)
                    drawDoorClearances(in: &context, transform: transform)
                    drawScannedObjects(in: &context, transform: transform)
                    drawWalls(in: &context, transform: transform)
                    drawWindows(in: &context, transform: transform)
                    drawDoors(in: &context, transform: transform)
                    for extra in additionalPlacements {
                        drawPlacementBox(extra, in: &context, transform: transform, dimmed: true)
                    }
                    if let placementPreview {
                        drawPlacementBox(placementPreview, in: &context, transform: transform, dimmed: false)
                    }
                    drawOverallDimensions(in: &context, transform: transform)
                }
                .contentShape(Rectangle())
                .gesture(placementDragGesture(transform: transform))
                .onTapGesture { location in
                    handleTap(at: location, transform: transform)
                }

                // Top-left legend & bottom hint
                VStack {
                    HStack(spacing: 8) {
                        legendChip(color: .primary, label: "Walls")
                        legendChip(color: .orange, label: "Doors (90 cm swing)")
                        legendChip(color: .cyan, label: "Windows")
                        if placementPreview != nil {
                            legendChip(color: statusColor(placementPreview!.status), label: "Drag to place")
                        }
                        Spacer()
                    }
                    Spacer()
                    HStack {
                        Text(placementPreview != nil
                             ? "Drag to move placement · Click furniture to highlight"
                             : "Click any furniture footprint to highlight")
                            .font(.caption)
                            .foregroundStyle(SjelText.secondary)
                            .padding(.horizontal, SjelSpacing.s)
                            .padding(.vertical, SjelSpacing.xs)
                            .glassEffect(.regular, in: Capsule())
                        Spacer()
                        Text(String(format: "%.1f m² · %d × %d cm", room.areaSqM, room.widthCM, room.depthCM))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(SjelText.secondary)
                            .padding(.horizontal, SjelSpacing.s)
                            .padding(.vertical, SjelSpacing.xs)
                            .glassEffect(.regular, in: Capsule())
                    }
                }
                .padding(SjelSpacing.m)
            }
            .background(
                LinearGradient(
                    colors: [Color(nsColor: .windowBackgroundColor), Color.primary.opacity(0.04)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }

    // MARK: - Coordinate Mapping (Room XZ metres -> Canvas points)

    private struct CanvasTransform {
        let scale: CGFloat
        let originX: CGFloat
        let originY: CGFloat
        let minX: Double
        let minZ: Double

        func point(x: Double, z: Double) -> CGPoint {
            CGPoint(
                x: originX + CGFloat(x - minX) * scale,
                y: originY + CGFloat(z - minZ) * scale
            )
        }

        func roomDelta(from translation: CGSize) -> (dx: Double, dz: Double) {
            guard scale > 0.001 else { return (0, 0) }
            return (Double(translation.width / scale), Double(translation.height / scale))
        }
    }

    private static func makeTransform(room: RoomGeometry, canvasSize: CGSize, padding: CGFloat) -> CanvasTransform {
        let spanX = max(room.bounds.size.width, 0.5)
        let spanZ = max(room.bounds.size.depth, 0.5)
        let availW = max(canvasSize.width - padding * 2, 40)
        let availH = max(canvasSize.height - padding * 2, 40)
        let scale = min(availW / CGFloat(spanX), availH / CGFloat(spanZ))
        let drawnW = CGFloat(spanX) * scale
        let drawnH = CGFloat(spanZ) * scale
        return CanvasTransform(
            scale: scale,
            originX: (canvasSize.width - drawnW) / 2,
            originY: (canvasSize.height - drawnH) / 2,
            minX: room.bounds.min.x,
            minZ: room.bounds.min.z
        )
    }

    // MARK: - Drawing

    private func drawGrid(in context: inout GraphicsContext, size: CGSize, transform: CanvasTransform) {
        let stepM = 0.5
        let startX = floor(room.bounds.min.x / stepM) * stepM
        let endX = ceil(room.bounds.max.x / stepM) * stepM
        let startZ = floor(room.bounds.min.z / stepM) * stepM
        let endZ = ceil(room.bounds.max.z / stepM) * stepM

        var path = Path()
        var x = startX
        while x <= endX + 0.001 {
            let p1 = transform.point(x: x, z: startZ)
            let p2 = transform.point(x: x, z: endZ)
            path.move(to: p1)
            path.addLine(to: p2)
            x += stepM
        }
        var z = startZ
        while z <= endZ + 0.001 {
            let p1 = transform.point(x: startX, z: z)
            let p2 = transform.point(x: endX, z: z)
            path.move(to: p1)
            path.addLine(to: p2)
            z += stepM
        }
        context.stroke(path, with: .color(.primary.opacity(0.06)), lineWidth: 0.75)
    }

    private func drawRoomEnvelope(in context: inout GraphicsContext, transform: CanvasTransform) {
        let topLeft = transform.point(x: room.bounds.min.x, z: room.bounds.min.z)
        let rect = CGRect(
            x: topLeft.x,
            y: topLeft.y,
            width: CGFloat(room.bounds.size.width) * transform.scale,
            height: CGFloat(room.bounds.size.depth) * transform.scale
        )
        context.fill(Path(rect), with: .color(.primary.opacity(0.025)))
        if room.wallSegments.isEmpty {
            context.stroke(Path(rect), with: .color(.primary.opacity(0.5)), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
        }
    }

    private func drawDoorClearances(in context: inout GraphicsContext, transform: CanvasTransform) {
        for door in room.doorSegments {
            let center = transform.point(x: door.centerX, z: door.centerZ)
            let radiusM = max(door.lengthM, Double(RoomFitCheck.doorClearanceCM) / 100.0)
            let r = CGFloat(radiusM) * transform.scale
            let circle = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            context.fill(circle, with: .color(.orange.opacity(0.06)))
            context.stroke(circle, with: .color(.orange.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
    }

    private func drawScannedObjects(in context: inout GraphicsContext, transform: CanvasTransform) {
        for obj in objects {
            guard let sourceID = obj.source_id, let vol = room.detectedObjects[sourceID] else { continue }
            let isHighlighted = highlightedObjectID == obj.id
            let center = transform.point(x: vol.center.x, z: vol.center.z)
            let w = max(CGFloat(vol.extents.width) * transform.scale, 10)
            let d = max(CGFloat(vol.extents.depth) * transform.scale, 10)
            let rect = CGRect(x: center.x - w / 2, y: center.y - d / 2, width: w, height: d)
            let shape = Path(roundedRect: rect, cornerRadius: 3)

            context.fill(shape, with: .color(isHighlighted ? .accentColor.opacity(0.28) : .secondary.opacity(0.14)))
            context.stroke(
                shape,
                with: .color(isHighlighted ? .accentColor : .secondary.opacity(0.45)),
                lineWidth: isHighlighted ? 2.2 : 1.0
            )

            if w >= 28 && d >= 16 {
                let label = Text(obj.category)
                    .font(.system(size: 9, weight: isHighlighted ? .semibold : .regular))
                    .foregroundStyle(isHighlighted ? Color.accentColor : Color.secondary)
                context.draw(label, at: center, anchor: .center)
            }
        }
    }

    private func drawWalls(in context: inout GraphicsContext, transform: CanvasTransform) {
        for seg in room.wallSegments {
            let p1 = transform.point(x: seg.x1, z: seg.z1)
            let p2 = transform.point(x: seg.x2, z: seg.z2)
            var path = Path()
            path.move(to: p1)
            path.addLine(to: p2)
            context.stroke(path, with: .color(.primary.opacity(0.85)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))

            if seg.lengthCM >= 60 {
                let mid = CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2 - 9)
                let label = Text("\(seg.lengthCM) cm")
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(SjelText.secondary)
                context.draw(label, at: mid, anchor: .center)
            }
        }
    }

    private func drawWindows(in context: inout GraphicsContext, transform: CanvasTransform) {
        for seg in room.windowSegments {
            let p1 = transform.point(x: seg.x1, z: seg.z1)
            let p2 = transform.point(x: seg.x2, z: seg.z2)
            var path = Path()
            path.move(to: p1)
            path.addLine(to: p2)
            context.stroke(path, with: .color(.cyan), style: StrokeStyle(lineWidth: 4.5, lineCap: .butt))
        }
    }

    private func drawDoors(in context: inout GraphicsContext, transform: CanvasTransform) {
        for seg in room.doorSegments {
            let p1 = transform.point(x: seg.x1, z: seg.z1)
            let p2 = transform.point(x: seg.x2, z: seg.z2)
            var path = Path()
            path.move(to: p1)
            path.addLine(to: p2)
            context.stroke(path, with: .color(.orange), style: StrokeStyle(lineWidth: 4.5, lineCap: .butt))
        }
    }

    private func drawPlacementBox(_ preview: PlacementPreviewBox, in context: inout GraphicsContext, transform: CanvasTransform, dimmed: Bool = false) {
        let center = transform.point(x: preview.center.x, z: preview.center.z)
        let w = max(CGFloat(preview.extents.width) * transform.scale, 14)
        let d = max(CGFloat(preview.extents.depth) * transform.scale, 14)
        let color = statusColor(preview.status)

        var rotated = context
        rotated.translateBy(x: center.x, y: center.y)
        rotated.rotate(by: Angle(degrees: -preview.yawDegrees))

        let localRect = CGRect(x: -w / 2, y: -d / 2, width: w, height: d)
        let shape = Path(roundedRect: localRect, cornerRadius: 4)
        rotated.fill(shape, with: .color(color.opacity(dimmed ? 0.16 : 0.28)))
        rotated.stroke(shape, with: .color(color.opacity(dimmed ? 0.7 : 1.0)), lineWidth: dimmed ? 1.5 : 2.2)

        // Front-edge orientation tick
        var tick = Path()
        tick.move(to: CGPoint(x: -min(w * 0.25, 14), y: -d / 2 + 4))
        tick.addLine(to: CGPoint(x: min(w * 0.25, 14), y: -d / 2 + 4))
        rotated.stroke(tick, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round))

        let labelText = "\(preview.label)\n\(preview.fitCheck.itemWidthCM)×\(preview.fitCheck.itemDepthCM) cm"
        let label = Text(labelText)
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(color)
        context.draw(label, at: center, anchor: .center)
    }

    private func drawOverallDimensions(in context: inout GraphicsContext, transform: CanvasTransform) {
        let topLeft = transform.point(x: room.bounds.min.x, z: room.bounds.min.z)
        let bottomRight = transform.point(x: room.bounds.max.x, z: room.bounds.max.z)
        let xSpanCM = Int((room.bounds.size.width * 100).rounded())
        let zSpanCM = Int((room.bounds.size.depth * 100).rounded())

        let topLabel = Text("\(xSpanCM) cm")
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(SjelText.secondary)
        context.draw(topLabel, at: CGPoint(x: (topLeft.x + bottomRight.x) / 2, y: max(topLeft.y - 16, 12)), anchor: .center)

        let leftLabel = Text("\(zSpanCM) cm")
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(SjelText.secondary)
        context.draw(leftLabel, at: CGPoint(x: max(topLeft.x - 20, 22), y: (topLeft.y + bottomRight.y) / 2), anchor: .center)
    }

    // MARK: - Gestures

    private func placementDragGesture(transform: CanvasTransform) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                guard placementPreview != nil else { return }
                if dragStartOffset == nil {
                    dragStartOffset = (placementOffsetX, placementOffsetZ)
                }
                guard let start = dragStartOffset else { return }
                let delta = transform.roomDelta(from: value.translation)
                // Snap lightly to 2 cm increments for crisp alignment.
                placementOffsetX = ((start.x + delta.dx) * 50.0).rounded() / 50.0
                placementOffsetZ = ((start.z + delta.dz) * 50.0).rounded() / 50.0
            }
            .onEnded { _ in
                dragStartOffset = nil
            }
    }

    private func handleTap(at point: CGPoint, transform: CanvasTransform) {
        for obj in objects {
            guard let sourceID = obj.source_id, let vol = room.detectedObjects[sourceID] else { continue }
            let center = transform.point(x: vol.center.x, z: vol.center.z)
            let w = max(CGFloat(vol.extents.width) * transform.scale, 14)
            let d = max(CGFloat(vol.extents.depth) * transform.scale, 14)
            let rect = CGRect(x: center.x - w / 2, y: center.y - d / 2, width: w, height: d)
            if rect.contains(point) {
                onSelectObject?(highlightedObjectID == obj.id ? nil : obj)
                return
            }
        }
        onSelectObject?(nil)
    }

    private func legendChip(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.caption).foregroundStyle(SjelText.secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .glassEffect(.regular, in: Capsule())
    }

    private func statusColor(_ status: PlacementPreviewBox.Status) -> Color {
        switch status {
        case .pass: .green
        case .tight: .orange
        case .blocked: .red
        }
    }
}
