import AppKit
import RealityKit
import Spatial
import SwiftUI
import simd

/// What the 3D stage shows when a room has a trained splat.
enum RoomDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case model = "Model"
    case photoreal = "Photoreal"
    case both = "Both"
    var id: String { rawValue }
}

/// A camera at eye height inside the room, in room coordinates (metres, y up).
struct WalkCamera: Equatable, Sendable {
    static let eyeHeight: Float = 1.6
    static let metresPerSecond: Float = 1.4
    private static let maxPitch: Float = 1.4

    var position: SIMD3<Float> = [0, eyeHeight, 0]
    /// Zero looks along -z. A positive yaw turns left.
    var yaw: Float = 0
    var pitch: Float = 0

    init() {}

    /// Starts in the middle of the room.
    init(in bounds: BoundingBox) {
        position = [bounds.center.x, min(bounds.min.y + Self.eyeHeight, bounds.max.y), bounds.center.z]
    }

    var forward: SIMD3<Float> {
        [-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch)]
    }

    /// Dragging moves the picture with the pointer, as in a map.
    mutating func look(dx: Float, dy: Float, radiansPerPoint: Float = 0.004) {
        yaw += dx * radiansPerPoint
        pitch = min(max(pitch + dy * radiansPerPoint, -Self.maxPitch), Self.maxPitch)
    }

    /// Moves on the floor plane, whatever the pitch, and stays inside `bounds`.
    mutating func move(forward ahead: Float, right: Float, up: Float = 0, within bounds: BoundingBox?) {
        position += SIMD3(-sin(yaw), 0, -cos(yaw)) * ahead + SIMD3(cos(yaw), 0, -sin(yaw)) * right + SIMD3(0, up, 0)
        if let bounds { position = simd_clamp(position, bounds.min, bounds.max) }
    }
}

/// The entities of the 3D stage. It has no view, so a test can render it with `RealityRenderer`.
@MainActor
final class RoomScene {
    enum Move: Hashable { case ahead, back, left, right, up, down, turnLeft, turnRight }

    let root = Entity()
    let camera = PerspectiveCamera()
    var walk = WalkCamera() { didSet { if inside { applyWalkCamera() } } }
    /// The movement keys held down in the inside view.
    var held: Set<Move> = []

    private let contentContainer = Entity()
    private let modelHolder = Entity()
    private let outlineHolder = Entity()
    private let splatHolder = Entity()
    private let ownItemHolder = Entity()
    private let placementHolder = Entity()
    private let highlightHolder = Entity()
    private var updates: EventSubscription?
    private var inside = false
    private var mode = RoomDisplayMode.model
    private var modelBounds: BoundingBox?
    private var photoStart: WalkCamera?
    private var photoFieldOfView: Float = 70
    private var lastPlacement: PlacementPreviewBox?
    private var lastAdditionalPlacements: [PlacementPreviewBox] = []
    private var lastHighlight: DetectedObjectVolume?
    private var loadedPlacementModelURL: URL?
    private var cachedPlacementEntity: Entity?
    private var ownItems: [OwnItemPlacement] = []
    private var ownItemModels: [URL: Entity] = [:]

    /// RealityKit sorts transparent entities by distance, so the splat would cover an overlay behind its centre.
    /// The overlays share this group, and `nearAnchor` puts the whole group in front of the splat.
    /// Measured on macOS 27.3: a splat itself ignores sort groups.
    private static let afterSplat = ModelSortGroup()

    /// An invisible speck just in front of the camera.
    private static func nearAnchor() -> Entity {
        var material = UnlitMaterial(color: .black)
        material.blending = .transparent(opacity: 0.0)
        material.writesDepth = false
        let anchor = ModelEntity(mesh: .generateBox(size: 0.0001), materials: [material])
        anchor.position = [0, 0, -0.02]
        anchor.components.set(ModelSortGroupComponent(group: afterSplat, order: 0))
        return anchor
    }

    init() {
        for holder in [modelHolder, outlineHolder, splatHolder, ownItemHolder, placementHolder, highlightHolder] {
            contentContainer.addChild(holder)
        }
        root.addChild(contentContainer)
        camera.addChild(Self.nearAnchor())

        // Balanced key + fill directional lights so parametric and textured USDZ scans read clearly.
        let keyLight = DirectionalLight()
        keyLight.light.intensity = 1600
        keyLight.light.color = .white
        keyLight.look(at: .zero, from: [3.5, 6.0, 4.0], relativeTo: nil)
        root.addChild(keyLight)

        let fillLight = DirectionalLight()
        fillLight.light.intensity = 700
        fillLight.light.color = NSColor(white: 0.92, alpha: 1.0)
        fillLight.look(at: .zero, from: [-4.0, 2.5, -3.5], relativeTo: nil)
        root.addChild(fillLight)
        applyMode()
    }

    func install(in content: inout RealityViewCameraContent) {
        guard updates == nil else { return }
        content.camera = .virtual
        content.add(root)
        content.add(camera)
        updates = content.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            self?.step(Float(event.deltaTime))
        }
    }

    // MARK: Model and splat

    func setModel(_ entity: Entity) {
        modelHolder.children.removeAll()
        outlineHolder.children.removeAll()
        modelHolder.addChild(entity)

        let bounds = entity.visualBounds(relativeTo: modelHolder)
        modelBounds = bounds
        let maxExtent = max(bounds.extents.x, bounds.extents.y, bounds.extents.z, 0.001)
        let normalizedScale = Float(2.6 / maxExtent)
        contentContainer.scale = SIMD3<Float>(repeating: normalizedScale)
        contentContainer.position = -bounds.center * normalizedScale
        resetWalk()

        applyMode()
        rebuildOverlays()
        rebuildOwnItems()
    }

    func clearModel() {
        for holder in [modelHolder, outlineHolder, ownItemHolder, placementHolder, highlightHolder] {
            holder.children.removeAll()
        }
        modelBounds = nil
        lastPlacement = nil
        lastAdditionalPlacements = []
        lastHighlight = nil
    }

    /// The splat is in the coordinates of the room model, so it needs no transform of its own.
    func setSplat(_ cloud: SplatCloud?, start: WalkCamera? = nil) throws {
        splatHolder.children.removeAll()
        photoStart = nil
        guard let cloud else { return }
        let entity = Entity()
        entity.components.set(GaussianSplatComponent(try Self.resource(cloud)))
        splatHolder.addChild(entity)
        photoStart = start
        if mode != .model { resetWalk() }
    }

    func setMode(_ next: RoomDisplayMode) {
        guard next != mode else { return }
        let changesCamera = mode == .model || next == .model
        mode = next
        if changesCamera { resetWalk() }
        applyMode()
        rebuildOverlays()
    }

    private func applyMode() {
        modelHolder.isEnabled = mode == .model
        splatHolder.isEnabled = mode != .model
        outlineHolder.isEnabled = mode == .both
        if mode == .both, outlineHolder.children.isEmpty, let model = modelHolder.children.first {
            outlineHolder.addChild(Self.outline(of: model, in: modelHolder))
        }
    }

    private static func resource(_ cloud: SplatCloud) throws -> GaussianSplatResource {
        let floatBytes = MemoryLayout<Float>.size
        let stride = cloud.floatsPerSplat * floatBytes
        let buffer = try LowLevelBuffer(descriptor: .init(capacity: (cloud.count * stride + 15) & ~15, sizeMultiple: 16))
        buffer.withUnsafeMutableBytes { target in
            cloud.values.withUnsafeBytes { target.copyMemory(from: $0) }
            if !cloud.isToneCorrected {
                SplatPLY.correctTone(target.bindMemory(to: Float.self), count: cloud.count, floatsPerSplat: cloud.floatsPerSplat)
            }
        }
        func property(_ format: MTLAttributeFormat, _ offset: Int) -> GaussianSplatResource.BufferDescriptor {
            .init(buffer: buffer, format: format, stride: stride, offset: offset * floatBytes)
        }
        let degree = GaussianSplatResource.SphericalHarmonicDegree(rawValue: UInt8(cloud.degree)) ?? .zero
        let resource = GaussianSplatResource(try .init(
            count: cloud.count,
            position: property(.float3, 0),
            scale: property(.float3, SplatCloud.scaleOffset),
            rotation: property(.float4, SplatCloud.rotationOffset),
            opacity: property(.float, SplatCloud.opacityOffset),
            sphericalHarmonics: (property(.float3, SplatCloud.harmonicsOffset), degree)
        ))
        // The defaults are `identity`. Trainers store the logarithm of the scale and the logit of the opacity.
        resource.scaleActivation = .exponential
        resource.opacityActivation = .sigmoid
        return resource
    }

    /// Each surface and object of the model as a box of thin edges. They draw over the splat,
    /// so a shift between the two stays visible.
    private static func outline(of model: Entity, in space: Entity) -> Entity {
        let result = Entity()
        forEachModel(in: model) { entity, component in
            let bounds = component.mesh.bounds
            let scale = entity.scale(relativeTo: space)
            let extents = bounds.extents * simd_abs(scale)
            result.addChild(makeWireframeBox(
                extents: Size3D(width: Double(extents.x), height: Double(extents.y), depth: Double(extents.z)),
                position: entity.convert(position: bounds.center, to: space),
                rotation: Rotation3D(entity.orientation(relativeTo: space)),
                color: .systemCyan, fillOpacity: 0, edgeThickness: 0.012, minimumExtent: 0.001, edgesOnTop: true))
        }
        return result
    }

    private static func forEachModel(in entity: Entity, _ body: (Entity, inout ModelComponent) -> Void) {
        if var component = entity.components[ModelComponent.self] { body(entity, &component) }
        for child in entity.children { forEachModel(in: child, body) }
    }

    // MARK: Camera

    func updateCamera(yaw: Float, pitch: Float, distance: Float) {
        inside = false
        held = []
        camera.camera.fieldOfViewInDegrees = 60
        let x = distance * cos(pitch) * sin(yaw)
        let y = distance * sin(pitch)
        let z = distance * cos(pitch) * cos(yaw)
        camera.look(at: .zero, from: SIMD3<Float>(x, y, z), relativeTo: nil)
    }

    func enterRoom() {
        guard !inside else { return }
        inside = true
        applyWalkCamera()
    }

    func resetWalk() {
        if mode != .model, let photoStart, modelBounds?.contains(photoStart.position) == true {
            walk = photoStart
        } else {
            walk = modelBounds.map { WalkCamera(in: $0) } ?? WalkCamera()
        }
    }

    /// Keep a wide window within the photographed area. RealityKit takes the vertical angle.
    func resize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let aspect = Float(size.width / size.height)
        let horizontal: Float = 72 * .pi / 180
        photoFieldOfView = min(70, 2 * atan(tan(horizontal / 2) / aspect) * 180 / .pi)
        if inside { applyWalkCamera() }
    }

    func step(forward distance: Float) {
        walk.move(forward: distance, right: 0, within: modelBounds)
    }

    /// The stage scales and centres the room. This gives the stage position of a point in room coordinates.
    func stagePosition(of roomPoint: SIMD3<Float>) -> SIMD3<Float> {
        contentContainer.convert(position: roomPoint, to: nil)
    }

    private func applyWalkCamera() {
        camera.camera.fieldOfViewInDegrees = mode == .model ? 70 : photoFieldOfView
        let eye = stagePosition(of: walk.position)
        camera.look(at: eye + walk.forward, from: eye, relativeTo: nil)
    }

    private func step(_ frameSeconds: Float) {
        guard inside, !held.isEmpty else { return }
        let seconds = min(frameSeconds, 0.1)
        let distance = WalkCamera.metresPerSecond * seconds
        func axis(_ plus: Move, _ minus: Move) -> Float { (held.contains(plus) ? 1 : 0) - (held.contains(minus) ? 1 : 0) }
        var next = walk
        next.yaw += axis(.turnLeft, .turnRight) * seconds * 1.5
        next.move(forward: axis(.ahead, .back) * distance, right: axis(.right, .left) * distance,
                  up: axis(.up, .down) * distance, within: modelBounds)
        walk = next
    }

    // MARK: Own items

    /// Shows the models at the poses of their detected objects. Returns the names of models that did not load.
    func setOwnItems(_ items: [OwnItemPlacement]) async -> [String] {
        ownItems = items
        var failed: [String] = []
        for item in items where ownItemModels[item.modelURL] == nil {
            let entity = try? await Entity(contentsOf: item.modelURL)
            guard !Task.isCancelled else { return [] }
            if let entity { ownItemModels[item.modelURL] = entity } else { failed.append(item.name) }
        }
        let used = Set(items.map(\.modelURL))
        for url in Array(ownItemModels.keys) where !used.contains(url) { ownItemModels[url] = nil }
        rebuildOwnItems()
        return failed
    }

    private func rebuildOwnItems() {
        ownItemHolder.children.removeAll()
        var shown: [DetectedObjectVolume] = []
        for item in ownItems {
            guard let template = ownItemModels[item.modelURL] else { continue }
            let model = template.clone(recursive: true)
            let box = item.volume
            let bounds = model.visualBounds(relativeTo: nil)
            let turns = item.extraTurns + OwnItemPose.automaticTurns(
                modelWidth: bounds.extents.x, modelDepth: bounds.extents.z,
                boxWidth: Float(box.extents.width), boxDepth: Float(box.extents.depth))
            // The pivot is on the floor of the box. The model keeps its real size.
            let pivot = Entity()
            pivot.name = item.name
            pivot.position = resolvedOverlayPosition(preferred: box.pose.position, height: box.extents.height)
            pivot.position.y -= Float(box.extents.height) / 2
            pivot.orientation = simd_quatf(angle: OwnItemPose.yaw(of: box) + Float(turns) * .pi / 2, axis: [0, 1, 0])
            model.position -= SIMD3(bounds.center.x, bounds.min.y, bounds.center.z)
            pivot.addChild(model)
            ownItemHolder.addChild(pivot)
            shown.append(box)
        }
        hideRoomPlanBoxes(at: shown)
    }

    /// A RoomPlan box is opaque and would hide the item model inside it.
    private func hideRoomPlanBoxes(at volumes: [DetectedObjectVolume]) {
        guard let model = modelHolder.children.first else { return }
        let centers = volumes.map { SIMD3<Float>(Float($0.center.x), Float($0.center.y), Float($0.center.z)) }
        Self.forEachModel(in: model) { entity, _ in
            let center = entity.visualBounds(relativeTo: modelHolder).center
            entity.isEnabled = !centers.contains { simd_distance($0, center) < 0.03 }
        }
    }

    // MARK: Overlays

    func loadPlacementModel(from url: URL?) async {
        guard url != loadedPlacementModelURL else { return }
        loadedPlacementModelURL = url
        cachedPlacementEntity = nil
        if let url {
            let entity = try? await Entity(contentsOf: url)
            guard loadedPlacementModelURL == url else { return }
            guard !Task.isCancelled else {
                // The next request for this model loads it again.
                loadedPlacementModelURL = nil
                return
            }
            cachedPlacementEntity = entity
        }
        rebuildOverlays()
    }

    /// Draws the current overlays again, after the model or its bounds changed.
    private func rebuildOverlays() {
        let (placement, additional, highlight) = (lastPlacement, lastAdditionalPlacements, lastHighlight)
        lastPlacement = nil
        lastAdditionalPlacements = []
        lastHighlight = nil
        placementHolder.children.removeAll()
        highlightHolder.children.removeAll()
        updateOverlays(placement: placement, additional: additional, highlight: highlight)
    }

    func updateOverlays(placement: PlacementPreviewBox?, additional: [PlacementPreviewBox] = [], highlight: DetectedObjectVolume?) {
        if placement != lastPlacement || additional != lastAdditionalPlacements {
            lastPlacement = placement
            lastAdditionalPlacements = additional
            placementHolder.children.removeAll()
            for extra in additional {
                let color: NSColor = switch extra.status {
                case .pass: .systemGreen
                case .tight: .systemOrange
                case .blocked: .systemRed
                }
                let pos = resolvedOverlayPosition(preferred: extra.pose.position, height: extra.extents.height)
                let box = Self.makeWireframeBox(
                    extents: extra.extents,
                    position: pos,
                    rotation: extra.pose.rotation,
                    color: color,
                    fillOpacity: 0.14,
                    edgeThickness: 0.016,
                    edgesOnTop: mode != .model
                )
                placementHolder.addChild(box)
            }
            if let placement {
                let color: NSColor = switch placement.status {
                case .pass: .systemGreen
                case .tight: .systemOrange
                case .blocked: .systemRed
                }
                let position = resolvedOverlayPosition(preferred: placement.pose.position, height: placement.extents.height)
                let hasRealModel = cachedPlacementEntity != nil
                let box = Self.makeWireframeBox(
                    extents: placement.extents,
                    position: position,
                    rotation: placement.pose.rotation,
                    color: color,
                    fillOpacity: hasRealModel ? 0.08 : 0.24,
                    edgeThickness: 0.022,
                    edgesOnTop: mode != .model
                )
                if let template = cachedPlacementEntity {
                    let model = template.clone(recursive: true)
                    let b = model.visualBounds(relativeTo: nil)
                    let sx = max(b.extents.x, 0.01)
                    let sy = max(b.extents.y, 0.01)
                    let sz = max(b.extents.z, 0.01)
                    let uniformScale = min(
                        Float(placement.extents.width) / sx,
                        min(Float(placement.extents.height) / sy, Float(placement.extents.depth) / sz)
                    )
                    // The holder scales, because the model can have a scale and position of its own.
                    let holder = Entity()
                    holder.name = "Placement model"
                    holder.scale = SIMD3<Float>(repeating: uniformScale)
                    holder.position = -b.center * uniformScale
                    holder.addChild(model)
                    box.addChild(holder)
                }
                placementHolder.addChild(box)
            }
        }

        if highlight != lastHighlight {
            lastHighlight = highlight
            highlightHolder.children.removeAll()
            if let highlight {
                let position = resolvedOverlayPosition(preferred: highlight.pose.position, height: highlight.extents.height)
                let box = Self.makeWireframeBox(
                    extents: highlight.extents,
                    position: position,
                    rotation: highlight.pose.rotation,
                    color: .systemCyan,
                    fillOpacity: 0.26,
                    edgeThickness: 0.024,
                    edgesOnTop: mode != .model
                )
                // Add a bright floating marker beacon above the selected furniture item.
                let beaconRadius: Float = 0.075
                let beaconMesh = MeshResource.generateSphere(radius: beaconRadius)
                let beaconMaterial = UnlitMaterial(color: .systemBlue)
                let beacon = ModelEntity(mesh: beaconMesh, materials: [beaconMaterial])
                beacon.position = SIMD3<Float>(0, Float(highlight.extents.height) / 2.0 + 0.16, 0)
                box.addChild(beacon)

                highlightHolder.addChild(box)
            }
        }
    }

    private func resolvedOverlayPosition(preferred: Point3D, height: Double) -> SIMD3<Float> {
        let preferredVec = SIMD3<Float>(Float(preferred.x), Float(preferred.y), Float(preferred.z))
        guard let bounds = modelBounds else { return preferredVec }
        let maxExtent = max(bounds.extents.x, bounds.extents.y, bounds.extents.z, 1.0)
        // If an older exported USDZ was re-centered differently from room.json coordinates,
        // keep the overlay inside the visible model floor plane.
        if simd_length(preferredVec - bounds.center) > maxExtent * 2.5 {
            return SIMD3<Float>(bounds.center.x, bounds.min.y + Float(height) / 2.0, bounds.center.z)
        }
        return preferredVec
    }

    /// `edgesOnTop` keeps the edges visible in a splat, whose surface covers a box of the same size.
    private static func makeWireframeBox(
        extents: Size3D,
        position: SIMD3<Float>,
        rotation: Rotation3D,
        color: NSColor,
        fillOpacity: Float,
        edgeThickness: Float,
        minimumExtent: Float = 0.05,
        edgesOnTop: Bool = false
    ) -> Entity {
        let container = Entity()
        container.position = position
        let q = rotation.quaternion
        container.orientation = simd_quatf(
            ix: Float(q.imag.x),
            iy: Float(q.imag.y),
            iz: Float(q.imag.z),
            r: Float(q.real)
        )

        let w = max(Float(extents.width), minimumExtent)
        let h = max(Float(extents.height), minimumExtent)
        let d = max(Float(extents.depth), minimumExtent)

        var fillMaterial = UnlitMaterial(color: color)
        fillMaterial.blending = .transparent(opacity: .init(floatLiteral: fillOpacity))
        // With depth, a transparent face hides the splat behind it.
        fillMaterial.writesDepth = !edgesOnTop
        if fillOpacity > 0 {
            let fillEntity = ModelEntity(mesh: .generateBox(width: w, height: h, depth: d), materials: [fillMaterial])
            if edgesOnTop { fillEntity.components.set(ModelSortGroupComponent(group: afterSplat, order: 1)) }
            container.addChild(fillEntity)
        }

        var edgeMaterial = UnlitMaterial(color: color)
        if edgesOnTop {
            edgeMaterial.blending = .transparent(opacity: 0.9)
            edgeMaterial.readsDepth = false
            edgeMaterial.writesDepth = false
        }
        let t = edgeThickness
        let xEdgeMesh = MeshResource.generateBox(width: w + t, height: t, depth: t)
        let yEdgeMesh = MeshResource.generateBox(width: t, height: h + t, depth: t)
        let zEdgeMesh = MeshResource.generateBox(width: t, height: t, depth: d + t)

        let hw = w / 2
        let hh = h / 2
        let hd = d / 2

        for sy in [-hh, hh] {
            for sz in [-hd, hd] {
                let edge = ModelEntity(mesh: xEdgeMesh, materials: [edgeMaterial])
                edge.position = [0, sy, sz]
                if edgesOnTop { edge.components.set(ModelSortGroupComponent(group: afterSplat, order: 2)) }
                container.addChild(edge)
            }
        }
        for sx in [-hw, hw] {
            for sz in [-hd, hd] {
                let edge = ModelEntity(mesh: yEdgeMesh, materials: [edgeMaterial])
                edge.position = [sx, 0, sz]
                if edgesOnTop { edge.components.set(ModelSortGroupComponent(group: afterSplat, order: 2)) }
                container.addChild(edge)
            }
        }
        for sx in [-hw, hw] {
            for sy in [-hh, hh] {
                let edge = ModelEntity(mesh: zEdgeMesh, materials: [edgeMaterial])
                edge.position = [sx, sy, 0]
                if edgesOnTop { edge.components.set(ModelSortGroupComponent(group: afterSplat, order: 2)) }
                container.addChild(edge)
            }
        }

        return container
    }
}
