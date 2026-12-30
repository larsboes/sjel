import Foundation
import RealityKit
import RoomsKit
import Testing
@testable import Sjel

struct RoomCameraTests {
    @Test func startsAtASupportedPhotoInRoomCoordinates() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let manifest = RoomSplatManifest(flat: "Example", stamp: "walk", trainer: "test", iterations: 1, splat_count: 1)
        let splat = RoomSplat(url: folder.appending(path: CaptureFiles.splat), modified: .now, manifest: manifest)
        let model = folder.appending(path: "room.usdz")
        let missing = await splat.startCamera(modelURL: model)
        #expect(missing == nil)

        // Rotate the walk 90 degrees about y, then translate it.
        let capture = try RoomCaptureManifest(flat: manifest.flat, stamp: manifest.stamp, device: "test",
                                              frame_count: 3, has_depth: false,
                                              room_from_capture: [0, 0, -1, 0, 0, 1, 0, 0, 1, 0, 0, 0, 2, 0, 3, 1])
        try JSONEncoder().encode(capture).write(to: folder.appending(path: CaptureFiles.captureManifest))
        let file = folder.appending(path: CaptureFiles.transforms)
        let frames = [6.0, 1, 1.2].map { x in
            ["transform_matrix": [[1, 0, 0, x], [0, 1, 0, 1.5], [0, 0, 1, 0], [0, 0, 0, 1]]]
        }
        try JSONEncoder().encode(["frames": frames]).write(to: file)
        let start = await splat.startCamera(modelURL: model)
        let camera = try #require(start)
        #expect(camera.position == SIMD3<Float>(2, 1.5, 2))
        #expect(simd_distance(camera.forward, [-1, 0, 0]) < 0.001)

        // A view of furniture wins over a nearby group of photos, unless a wall blocks the view.
        let plan = folder.appending(path: "room.json")
        let room = """
        {"walls":[
            {"dimensions":[8,3,0],"transform":[1,0,0,0,0,1,0,0,0,0,1,0,0,1,-4,1]},
            {"dimensions":[8,3,0],"transform":[1,0,0,0,0,1,0,0,0,0,1,0,0,1,4,1]}
        ],"objects":[
            {"identifier":"chair","dimensions":[1,1,1],"transform":[1,0,0,0,0,1,0,0,0,0,1,0,-1,1,-3,1]}
        ]}
        """
        try Data(room.utf8).write(to: plan)
        let visible = await splat.startCamera(modelURL: model)
        #expect(visible?.position == SIMD3<Float>(2, 1.5, -3))
        let wall = #"{"dimensions":[2,3,0],"transform":[0,0,1,0,0,1,0,0,-1,0,0,0,0,1,-3,1]},"#
        try Data(room.replacingOccurrences(of: #""walls":["#, with: #""walls":["# + wall).utf8).write(to: plan)
        let blocked = await splat.startCamera(modelURL: model)
        #expect(blocked == start)

        // A malformed frame and a camera aimed at the ceiling cannot provide a level view.
        try Data(#"{"frames":[{"transform_matrix":[[]]},{"transform_matrix":[[1,0,0,0],[0,0,-1,1],[0,1,0,0],[0,0,0,1]]}]}"#.utf8)
            .write(to: file)
        let unavailable = await splat.startCamera(modelURL: model)
        #expect(unavailable == nil)
    }

    @MainActor
    @Test func photoAndOutlineShareTheCameraAcrossResizes() throws {
        let scene = RoomScene()
        var start = WalkCamera()
        start.position = [1, 1, 0]
        start.yaw = 0.3
        let cloud = try SplatPLY.parse(SplatFixture.ply([FixtureSplat(position: .zero, color: [1, 0, 0])]))
        try scene.setSplat(cloud, start: start)
        scene.setMode(.photoreal)
        scene.enterRoom()
        scene.setModel(ModelEntity(mesh: .generateBox(size: 4)))
        #expect(scene.walk == start)
        scene.step(forward: 0.2)
        let moved = scene.walk
        #expect(moved != start)
        scene.setMode(.both)
        scene.resize(CGSize(width: 1600, height: 900))
        #expect(scene.walk == moved)
        #expect((44...45).contains(scene.camera.camera.fieldOfViewInDegrees))
        scene.resize(CGSize(width: 900, height: 1600))
        #expect(scene.camera.camera.fieldOfViewInDegrees == 70)
        scene.resetWalk()
        #expect(scene.walk == start)
        scene.setMode(.model)
        #expect(scene.walk != start)
        scene.setMode(.photoreal)
        #expect(scene.walk == start)
        scene.setModel(ModelEntity(mesh: .generateBox(size: 1)))
        #expect(scene.walk != start)
    }
}
