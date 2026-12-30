import AppKit
import Metal
import RealityKit
import RoomsKit
import Spatial
import Testing
@testable import Sjel

/// Renders the 3D stage offscreen and looks at the pixels. With `SJEL_SNAPSHOT_DIR`, it keeps the images there.
@MainActor
@Suite(.serialized)
struct RoomSceneRenderTests {
    /// The synthetic room: x -2…2, y 0…2.5, z -1.5…1.5, away from the origin to catch a lost offset.
    nonisolated private static let offset = SIMD3<Float>(3, -1, 2)
    nonisolated private static let half = SIMD3<Float>(2, 1.25, 1.5)
    nonisolated private static let center = offset + SIMD3(0, 1.25, 0)
    nonisolated private static let size = 640

    private struct Marker {
        let corner: SIMD3<Float>
        let color: SIMD3<Float>
        var position: SIMD3<Float> { center + corner * half }
    }

    private static let markers = [
        Marker(corner: [-1, -1, -1], color: [1, 0, 0]), Marker(corner: [1, -1, -1], color: [0, 1, 0]),
        Marker(corner: [-1, 1, -1], color: [0, 0, 1]), Marker(corner: [1, 1, -1], color: [1, 1, 0]),
        Marker(corner: [-1, -1, 1], color: [1, 0, 1]), Marker(corner: [1, -1, 1], color: [0, 1, 1]),
        Marker(corner: [-1, 1, 1], color: [1, 0.5, 0]), Marker(corner: [1, 1, 1], color: [0.8, 0.8, 0.8]),
    ]

    private static func markerCloud() throws -> SplatCloud {
        try SplatPLY.parse(SplatFixture.ply(markers.map { FixtureSplat(position: $0.position, color: $0.color) }, shuffled: true))
    }

    private static func room(object: DetectedObjectVolume? = nil) -> Entity {
        let room = Entity()
        let shell = ModelEntity(mesh: .generateBox(size: half * 2), materials: [SimpleMaterial(color: .gray, isMetallic: false)])
        shell.position = center
        shell.name = "Wall0"
        room.addChild(shell)
        if let object {
            let box = ModelEntity(mesh: .generateBox(width: Float(object.extents.width), height: Float(object.extents.height),
                                                     depth: Float(object.extents.depth)), materials: [SimpleMaterial()])
            box.position = SIMD3(Float(object.center.x), Float(object.center.y), Float(object.center.z))
            box.orientation = simd_quatf(angle: OwnItemPose.yaw(of: object), axis: [0, 1, 0])
            box.name = "Bed0"
            room.addChild(box)
        }
        return room
    }

    private struct Picture {
        let pixels: [UInt8]
        subscript(x: Int, y: Int) -> SIMD3<Int> {
            let i = (y * size + x) * 4
            return [Int(pixels[i + 2]), Int(pixels[i + 1]), Int(pixels[i])]
        }
    }

    private static func render(_ scene: RoomScene, name: String) async throws -> Picture {
        let renderer = try RealityRenderer()
        renderer.cameraSettings.colorBackground = .color(CGColor(gray: 0, alpha: 1))
        renderer.entities.append(contentsOf: [scene.root, scene.camera])
        renderer.activeCamera = scene.camera
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: size, height: size, mipmapped: false)
        description.usage = [.renderTarget, .shaderRead]
        description.storageMode = .shared
        let device = try #require(MTLCreateSystemDefaultDevice())
        let texture = try #require(device.makeTexture(descriptor: description))
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        // RealityKit sorts splats in the background, so the first frames can miss them.
        for _ in 0..<12 {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                do { try renderer.updateAndRender(deltaTime: 1 / 60, cameraOutput: output, onComplete: { _ in done.resume() }) }
                catch { Issue.record(error); done.resume() }
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        renderer.entities.removeAll()
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        texture.getBytes(&pixels, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
        let image = pixels.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
        }
        try TodaySnapshotTests.save(NSBitmapImageRep(cgImage: #require(image)), as: name)
        return Picture(pixels: pixels)
    }

    /// Where a point of the room must appear, from the camera pose alone.
    private static func pixel(of point: SIMD3<Float>, in scene: RoomScene) -> (x: Int, y: Int) {
        let p = scene.camera.convert(position: scene.stagePosition(of: point), from: nil)
        let focal = Float(size) / 2 / tan(scene.camera.camera.fieldOfViewInDegrees * .pi / 360)
        return (Int((Float(size) / 2 + focal * p.x / -p.z).rounded()), Int((Float(size) / 2 - focal * p.y / -p.z).rounded()))
    }

    /// The best colour match within 4 pixels. A far marker is only a few pixels wide, and an edge can cross it.
    private static func mismatch(_ picture: Picture, _ marker: Marker, in scene: RoomScene) -> Int {
        let at = pixel(of: marker.position, in: scene)
        return (-4...4).flatMap { dx in (-4...4).map { dy in distance(picture[at.x + dx, at.y + dy], marker.color) } }.min()!
    }

    private static func distance(_ a: SIMD3<Int>, _ color: SIMD3<Float>) -> Int {
        (0..<3).map { abs(a[$0] - Int((color[$0] * 255).rounded())) }.max()!
    }

    @Test func splatsSitOnTheCornersOfTheModel() async throws {
        let scene = RoomScene()
        scene.setModel(Self.room())
        try scene.setSplat(Self.markerCloud())
        scene.updateCamera(yaw: 0.65, pitch: 0.58, distance: 4.2)
        scene.setMode(.photoreal)
        let photoreal = try await Self.render(scene, name: "photoreal")
        for marker in Self.markers {
            #expect(Self.mismatch(photoreal, marker, in: scene) < 30, "\(marker.corner)")
        }
        #expect(photoreal[Self.size / 2, Self.size / 2] == [0, 0, 0], "The model must be hidden")

        scene.setMode(.both)
        let both = try await Self.render(scene, name: "both")
        // The middle of the edge between two back corners.
        let edge = Self.pixel(of: Self.center + SIMD3(0, 1, -1) * Self.half, in: scene)
        #expect((-2...2).contains { both[edge.x, edge.y + $0].z > 100 }, "The outline must show")
        for marker in Self.markers {
            #expect(Self.mismatch(both, marker, in: scene) < 60, "\(marker.corner)")
        }

        scene.setMode(.model)
        let model = try await Self.render(scene, name: "model")
        #expect(model[Self.size / 2, Self.size / 2] != [0, 0, 0])
        #expect(model[Self.size / 2, Self.size / 2] != both[Self.size / 2, Self.size / 2])
    }

    /// A room painted with splats: orange floor, one blue wall, grey walls, a green block. The pictures show how
    /// the outline reads against a dense splat.
    @Test func denseRoomShowsItsColours() async throws {
        var splats: [FixtureSplat] = []
        func paint(_ a: SIMD3<Float>, _ u: SIMD3<Float>, _ v: SIMD3<Float>, _ color: SIMD3<Float>) {
            let nu = Int(simd_length(u) / 0.04), nv = Int(simd_length(v) / 0.04)
            for i in 0...nu {
                for j in 0...nv {
                    let shade: Float = (i / 10 + j / 10).isMultiple(of: 2) ? 1 : 0.8
                    splats.append(FixtureSplat(position: a + u * Float(i) / Float(nu) + v * Float(j) / Float(nv),
                                               color: color * shade, radius: [0.026, 0.025, 0.024], opacity: 4))
                }
            }
        }
        let low = Self.center - Self.half, size = Self.half * 2
        let x = SIMD3(size.x, 0, 0), y = SIMD3(0, size.y, 0), z = SIMD3(0, 0, size.z)
        paint(low, x, z, [0.8, 0.5, 0.25])
        paint(low, x, y, [0.25, 0.4, 0.8])
        paint(low, z, y, [0.75, 0.75, 0.75])
        let block = low + SIMD3(0.5, 0, 0.4), bx = SIMD3<Float>(1, 0, 0), by = SIMD3<Float>(0, 0.6, 0), bz = SIMD3<Float>(0, 0, 2)
        for (a, u, v) in [(block + by, bx, bz), (block + bz, bx, by), (block + bx, bz, by), (block, bz, by)] { paint(a, u, v, [0.3, 0.7, 0.3]) }
        let middle = block + (bx + by + bz) / 2
        let position = Point3D(x: Double(middle.x), y: Double(middle.y), z: Double(middle.z))
        let volume = DetectedObjectVolume(sourceID: "b", center: position, extents: Size3D(width: 1, height: 0.6, depth: 2),
                                          pose: Pose3D(position: position, rotation: .identity))

        let scene = RoomScene()
        scene.setModel(Self.room(object: volume))
        try scene.setSplat(SplatPLY.parse(SplatFixture.ply(splats)))
        scene.updateCamera(yaw: 0.65, pitch: 0.58, distance: 4.2)
        scene.setMode(.photoreal)
        let photoreal = try await Self.render(scene, name: "dense-photoreal")
        // The centre of a light tile on the floor, 5 cm from its edges at least.
        let floor = low + SIMD3(3.4, 0, 2.6)
        let at = Self.pixel(of: floor, in: scene)
        let light = Self.distance(photoreal[at.x, at.y], [0.8, 0.5, 0.25]), dark = Self.distance(photoreal[at.x, at.y], [0.64, 0.4, 0.2])
        #expect(min(light, dark) < 16, "\(photoreal[at.x, at.y])")

        scene.setMode(.both)
        let both = try await Self.render(scene, name: "dense-both")
        // The splat must stay as it was beside the edges, and an edge behind it must still show.
        #expect((0..<3).allSatisfy { abs(both[at.x, at.y][$0] - photoreal[at.x, at.y][$0]) < 6 }, "\(both[at.x, at.y])")
        let hidden = Self.pixel(of: middle + [-0.5, -0.3, 0.5], in: scene)
        #expect((-2...2).contains { both[hidden.x, hidden.y + $0].z > 120 }, "An edge behind the block must show")
        scene.updateOverlays(placement: nil, highlight: volume)
        scene.setMode(.photoreal)
        let marked = try await Self.render(scene, name: "dense-photoreal-highlight")
        let beacon = Self.pixel(of: middle + [0, 0.3 + 0.16, 0], in: scene)
        #expect(marked[beacon.x, beacon.y].z > 180, "The marker ball must stay visible")
        let edge = Self.pixel(of: middle + [0.5, 0.3, 0], in: scene)
        #expect(marked[edge.x, edge.y].z > 150 && photoreal[edge.x, edge.y].z < 120, "The box edges must stay visible")
        // From another side, the box is behind the centre of the splat and behind a wall.
        for yaw in TodaySnapshotTests.keepsImages ? [Float(-2.2), 2.2] : [-2.2] {
            scene.updateCamera(yaw: yaw, pitch: 0.58, distance: 4.2)
            scene.updateOverlays(placement: nil, highlight: nil)
            let plain = try await Self.render(scene, name: "dense-plain\(yaw)")
            scene.updateOverlays(placement: nil, highlight: volume)
            let turned = try await Self.render(scene, name: "dense-highlight\(yaw)")
            for side in [SIMD3<Float>(0.5, 0.3, 0), [-0.5, 0.3, 0], [0.5, -0.3, 0], [-0.5, -0.3, 0]] {
                let edge = Self.pixel(of: middle + side, in: scene)
                let change = (-2...2).map { dy in
                    (0..<3).map { abs(turned[edge.x, edge.y + dy][$0] - plain[edge.x, edge.y + dy][$0]) }.max()!
                }.max()!
                #expect(change > 20, "yaw \(yaw), edge \(side)")
            }
        }
        scene.setMode(.both)
        scene.updateOverlays(placement: nil, highlight: nil)

        // Two more pictures to look at. No check reads them.
        guard TodaySnapshotTests.keepsImages else { return }
        scene.enterRoom()
        scene.walk.look(dx: 120, dy: -60)
        scene.step(forward: -1.2)
        _ = try await Self.render(scene, name: "dense-inside-both")
        scene.setMode(.photoreal)
        _ = try await Self.render(scene, name: "dense-inside")
    }

    /// Draws a trained splat and optional room model from outside and inside, to look at. Set
    /// `TEST_RUNNER_SJEL_SPLAT` to a `splat.ply` and `TEST_RUNNER_SJEL_ROOM_MODEL` to its `.usdz`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SJEL_SPLAT"] != nil))
    func trainedSplatOpens() async throws {
        let environment = ProcessInfo.processInfo.environment
        let scene = RoomScene()
        let cloud = try await SplatPLY.load(URL(filePath: #require(environment["SJEL_SPLAT"])))
        if let path = environment["SJEL_ROOM_MODEL"] {
            scene.setModel(try await Entity(contentsOf: URL(filePath: path)))
        } else {
            let shell = ModelEntity(mesh: .generateBox(size: [4, 2.5, 5]), materials: [SimpleMaterial()])
            shell.position = [0, 0.05, 0]
            scene.setModel(shell)
        }
        try scene.setSplat(cloud)
        scene.updateCamera(yaw: 0.65, pitch: 0.58, distance: 4.2)
        scene.setMode(.both)
        _ = try await Self.render(scene, name: "trained-both")
        scene.setMode(.photoreal)
        scene.enterRoom()
        let picture = try await Self.render(scene, name: "trained-inside")
        let lit = stride(from: 0, to: Self.size, by: 8).flatMap { y in stride(from: 0, to: Self.size, by: 8).map { picture[$0, y] } }
            .filter { $0.max() > 20 }.count
        #expect(lit > (Self.size / 8) * (Self.size / 8) / 2, "The inside view is mostly black")
    }

    @Test func insideViewLooksFromEyeHeight() async throws {
        let scene = RoomScene()
        scene.setModel(Self.room())
        try scene.setSplat(Self.markerCloud())
        scene.setMode(.photoreal)
        scene.enterRoom()
        #expect(simd_distance(scene.walk.position, Self.offset + [0, WalkCamera.eyeHeight, 0]) < 0.001)
        scene.walk.look(dx: 100, dy: 0)
        scene.step(forward: -1)
        let picture = try await Self.render(scene, name: "inside")
        let seen = Self.markers.filter { marker in
            let at = Self.pixel(of: marker.position, in: scene)
            let depth = scene.camera.convert(position: scene.stagePosition(of: marker.position), from: nil).z
            guard depth < 0, (0..<Self.size).contains(at.x), (0..<Self.size).contains(at.y) else { return false }
            #expect(Self.distance(picture[at.x, at.y], marker.color) < 30, "\(marker.corner): \(picture[at.x, at.y])")
            return true
        }
        #expect(!seen.isEmpty)
    }

    @Test func overlaysAndOwnItemsWorkInEveryMode() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "RoomSceneRenderTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // 2.0 × 0.5 × 1.0 m, with its origin at a corner. The detected box is 1.0 wide and 2.0 deep.
        let file = folder.appending(path: "Bed 2026-12-22.usda")
        try Self.usdaBox(width: 2, height: 0.5, depth: 1).write(to: file, atomically: true, encoding: .utf8)
        let center = Self.offset + SIMD3(0.4, 0.3, 0.1)
        let position = Point3D(x: Double(center.x), y: Double(center.y), z: Double(center.z))
        let volume = DetectedObjectVolume(
            sourceID: "bed", center: position, extents: Size3D(width: 1, height: 0.6, depth: 2),
            pose: Pose3D(position: position, rotation: Rotation3D(angle: .degrees(20), axis: .y)))
        let placement = OwnItemPlacement(id: "bed", name: "Bed", modelURL: file, volume: volume, extraTurns: 0)

        let scene = RoomScene()
        scene.setModel(Self.room(object: volume))
        try scene.setSplat(Self.markerCloud())
        scene.updateCamera(yaw: 0.65, pitch: 0.58, distance: 4.2)
        let failed = await scene.setOwnItems([placement])
        #expect(failed.isEmpty)

        let pivot = try #require(scene.root.findEntity(named: "Bed"))
        let model = try #require(pivot.children.first)
        let bounds = model.visualBounds(relativeTo: pivot)
        #expect(abs(bounds.min.y) < 0.001 && simd_length(SIMD2(bounds.center.x, bounds.center.z)) < 0.001)
        #expect(simd_distance(bounds.extents, [2, 0.5, 1]) < 0.001, "Real size, not the box size")
        #expect(simd_distance(pivot.position, center - [0, 0.3, 0]) < 0.001, "On the floor of the box")
        // A quarter turn puts the long side along the 2 m side of the box.
        let long = pivot.orientation.act([1, 0, 0])
        let boxDepth = simd_quatf(angle: 20 * .pi / 180, axis: [0, 1, 0]).act([0, 0, 1])
        #expect(abs(simd_dot(long, boxDepth)) > 0.999)
        #expect(scene.root.findEntity(named: "Bed0")?.isEnabled == false)

        // In the model view the opaque shell hides the marker, so its pictures are only to look at.
        for mode in RoomDisplayMode.allCases where mode != .model || TodaySnapshotTests.keepsImages {
            scene.setMode(mode)
            scene.updateOverlays(placement: nil, highlight: nil)
            let plain = try await Self.render(scene, name: "items-\(mode.rawValue)")
            scene.updateOverlays(placement: nil, highlight: volume)
            let marked = try await Self.render(scene, name: "items-\(mode.rawValue)-highlight")
            // The marker ball floats above the box.
            let at = Self.pixel(of: center + [0, 0.3 + 0.16, 0], in: scene)
            if mode != .model { #expect(plain[at.x, at.y] != marked[at.x, at.y], "\(mode)") }
        }

        _ = await scene.setOwnItems([])
        #expect(scene.root.findEntity(named: "Bed0")?.isEnabled == true)
    }

    /// The preview fits its box although the file has its own unit and transform.
    @Test func placementModelFitsItsBox() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "RoomSceneRenderTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Shelf.usda")
        let usda = Self.usdaBox(width: 200, height: 50, depth: 100)
            .replacingOccurrences(of: "metersPerUnit = 1", with: "metersPerUnit = 0.01")
            .replacingOccurrences(of: "def Xform \"Item\" {", with: """
            def Xform "Item" {
                double3 xformOp:translate = (30, 0, 0)
                double3 xformOp:scale = (2, 2, 2)
                uniform token[] xformOpOrder = ["xformOp:translate", "xformOp:scale"]
            """)
        try usda.write(to: file, atomically: true, encoding: .utf8)

        let scene = RoomScene()
        // A cancelled load does not block the next one.
        let cancelled = Task { await scene.loadPlacementModel(from: file) }
        cancelled.cancel()
        await cancelled.value
        await scene.loadPlacementModel(from: file)

        let position = Point3D(x: 1, y: 0.25, z: 0)
        scene.updateOverlays(placement: PlacementPreviewBox(
            label: "Shelf", center: position, extents: Size3D(width: 2, height: 0.5, depth: 1),
            pose: Pose3D(position: position, rotation: Rotation3D()), status: .pass,
            rotated90Degrees: false, yawDegrees: 0, statusReason: "",
            fitCheck: RoomFitCheck(
                id: "shelf", itemName: "Shelf", itemWidthCM: 200, itemDepthCM: 100, itemHeightCM: 50,
                remainingAlongLongCM: 100, remainingAlongShortCM: 100, remainingHeightCM: nil,
                footprint3D: Size3D(width: 2, height: 0.5, depth: 1), verdict: .comfortable, note: "")), highlight: nil)
        let model = try #require(scene.root.findEntity(named: "Placement model"))
        let box = try #require(model.parent)
        let bounds = model.visualBounds(relativeTo: box)
        #expect(simd_distance(bounds.extents, [2, 0.5, 1]) < 0.001, "\(bounds.extents)")
        #expect(simd_length(bounds.center) < 0.001, "\(bounds.center)")
    }

    private static func usdaBox(width w: Float, height h: Float, depth d: Float) -> String {
        """
        #usda 1.0
        ( defaultPrim = "Item"
          metersPerUnit = 1
          upAxis = "Y" )
        def Xform "Item" {
            def Mesh "Box" {
                int[] faceVertexCounts = [4, 4, 4, 4, 4, 4]
                int[] faceVertexIndices = [0,3,2,1, 4,5,6,7, 0,1,5,4, 1,2,6,5, 2,3,7,6, 3,0,4,7]
                point3f[] points = [(0,0,0),(\(w),0,0),(\(w),\(h),0),(0,\(h),0),(0,0,\(d)),(\(w),0,\(d)),(\(w),\(h),\(d)),(0,\(h),\(d))]
                uniform token subdivisionScheme = "none"
            }
        }
        """
    }
}
