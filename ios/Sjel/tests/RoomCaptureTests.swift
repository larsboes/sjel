import ARKit
import ImageIO
import RoomsKit
import RoomsUI
import simd
import SjelKit
import SwiftUI
import XCTest
@testable import Sjel

final class RoomCaptureTests: XCTestCase {
    private var temp: URL!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appending(path: "RoomCaptureTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: temp) }

    // MARK: Frame selection

    /// 1450 px focal length at 1/100 s.
    private func sample(_ time: TimeInterval, x: Float = 0, degrees: Float = 0, tracking: Bool = true, blur: Float = 14.5) -> CameraSample {
        CameraSample(timestamp: time, isTracking: tracking, pose: pose(x: x, degrees: degrees), blurPerRadianPerSecond: blur)
    }

    private func pose(x: Float = 0, y: Float = 0, z: Float = 0, degrees: Float = 0) -> simd_float4x4 {
        var matrix = simd_float4x4(simd_quatf(angle: degrees * .pi / 180, axis: [0, 1, 0]))
        matrix.columns.3 = [x, y, z, 1]
        return matrix
    }

    func testSelectorKeepsAFrameAfterEnoughMovementOrRotation() {
        var selector = FrameSelector()
        XCTAssertEqual(selector.consider(sample(0)), .settling)
        XCTAssertEqual(selector.consider(sample(0.1)), .keep)
        selector.markKept(sample(0.1))
        XCTAssertEqual(selector.consider(sample(0.2, x: 0.03)), .tooClose)
        XCTAssertEqual(selector.consider(sample(0.3, x: 0.06)), .tooClose)
        XCTAssertEqual(selector.consider(sample(0.4, x: 0.09)), .keep)
        selector.markKept(sample(0.4, x: 0.09))
        for step in 1...3 {
            XCTAssertEqual(selector.consider(sample(0.4 + Double(step) * 0.1, x: 0.09, degrees: Float(step) * 2)), .tooClose)
        }
        XCTAssertEqual(selector.consider(sample(0.8, x: 0.09, degrees: 8.1)), .keep)
    }

    func testSelectorRetriesAFrameTheWriterDropped() {
        var selector = FrameSelector()
        _ = selector.consider(sample(0))
        XCTAssertEqual(selector.consider(sample(0.1)), .keep)
        XCTAssertEqual(selector.consider(sample(0.2)), .keep, "not marked as kept, so the next one is tried")
    }

    func testSelectorRejectsBlurByExposureAndNeedsTwoTrackedSamples() {
        var selector = FrameSelector()
        _ = selector.consider(sample(0))
        // 40 degrees per second smears about 10 px at 1/100 s, and 2.5 px at 1/400 s.
        XCTAssertEqual(selector.consider(sample(0.1, degrees: 4)), .tooFast)
        XCTAssertEqual(selector.consider(sample(0.2, degrees: 8, blur: 14.5 / 4)), .keep)
        XCTAssertEqual(selector.consider(sample(0.3, tracking: false)), .notTracking)
        XCTAssertEqual(selector.consider(sample(0.4)), .settling)
        XCTAssertEqual(selector.consider(sample(0.5)), .keep)
        XCTAssertEqual(selector.consider(sample(5)), .settling, "the gap says nothing about the speed")
    }

    func testSelectorWaitsForTheWorldMapAndSpacesOutWhenHot() {
        var selector = FrameSelector(settleTime: 2)
        XCTAssertEqual(selector.consider(sample(100)), .settling)
        XCTAssertEqual(selector.consider(sample(101.9)), .settling)
        XCTAssertEqual(selector.consider(sample(102)), .settling)
        XCTAssertEqual(selector.consider(sample(102.1)), .keep)
        selector.markKept(sample(102.1))
        XCTAssertEqual(selector.consider(sample(102.4, x: 0.09), spacing: 2), .tooClose)
        XCTAssertEqual(selector.consider(sample(102.5, x: 0.09), spacing: 1), .keep)
    }

    func testHintWaitsForRepeatedBlurAndHidesWhenTrackingFails() {
        var selector = FrameSelector()
        _ = selector.consider(sample(0))
        for i in 1...4 {
            XCTAssertEqual(selector.consider(sample(Double(i) / 10, degrees: Float(i * 5))), .tooFast)
            XCTAssertEqual(selector.hint, i == 4 ? .slow : .start)
        }
        XCTAssertEqual(selector.consider(sample(0.5, degrees: 20)), .keep)
        XCTAssertEqual(selector.hint, .slow)
        _ = selector.consider(sample(0.6, tracking: false))
        XCTAssertNil(selector.hint)
    }

    func testHintUsesOnlyKeptFramesAndLooksForANearbySecondHeight() {
        var selector = FrameSelector()
        for i in 0..<10 {
            selector.markKept(sample(Double(i), x: Float(i) / 10))
        }
        _ = selector.consider(sample(10, x: 2))
        XCTAssertEqual(selector.hint, .height)
        let otherView = CameraSample(timestamp: 11, isTracking: true, pose: pose(x: 0.9, y: 0.35, degrees: 36), blurPerRadianPerSecond: 1)
        selector.markKept(otherView)
        _ = selector.consider(otherView)
        XCTAssertEqual(selector.hint, .height, "a different view should not count as a second height")
        selector.markKept(CameraSample(timestamp: 12, isTracking: true, pose: pose(x: 0.9, y: 0.35), blurPerRadianPerSecond: 1))
        _ = selector.consider(sample(13))
        XCTAssertEqual(selector.hint, .start)
        selector.markKept(sample(14, x: 1.8))
        XCTAssertEqual(selector.hint, .overlap)
        _ = selector.consider(sample(18))
        XCTAssertEqual(selector.hint, .start)
        selector.markKept(sample(19, x: 1.8, degrees: 50))
        XCTAssertEqual(selector.hint, .overlap)
    }

    @MainActor
    func testRoomScanPromptsOnANarrowScreen() throws {
        let saved = RoomScanView.photoSummary(.saved(photos: 20), fitModel: false)
        XCTAssertTrue(saved.contains("Refresh Apartment"))
        XCTAssertTrue(saved.contains("may not line up"))
        for outcome in [RoomFrameRecorder.Outcome.nothingRecorded, .failed] {
            XCTAssertFalse(RoomScanView.photoSummary(outcome, fitModel: true).contains("Refresh Apartment"))
        }
        let prompts = FrameSelector.Hint.allCases.map { RoomScanNotice(status: "Move around the room.", tip: $0.rawValue) }
        let view = VStack {
            ForEach(prompts.indices, id: \.self) { prompts[$0] }
            RoomScanNotice(status: "Saved." + saved, tip: nil)
        }
        .frame(width: 288)
        .background(.black)
        .environment(\.colorScheme, .dark)
        let image = try XCTUnwrap(ImageRenderer(content: view).uiImage)
        XCTAssertEqual(image.size.width, 288)
        XCTAssertGreaterThan(image.size.height, 200)
        let shot = XCTAttachment(image: image)
        shot.lifetime = .keepAlways
        add(shot)
    }

    // MARK: Intrinsics, transforms and points

    @MainActor
    func testGuidedAnglesAndRequest() throws {
        XCTAssertTrue(GuidedWalk.sameOrigin(pose()))
        XCTAssertFalse(GuidedWalk.sameOrigin(pose(x: 0.2)))
        XCTAssertFalse(GuidedWalk.sameOrigin(pose(degrees: 12)))
        let target = WalkGuide.Target(label: "table", stand: [0, 0, 0], aim: [0, 0, -2], angles: 1)
        XCTAssertTrue(target.cue(camera: pose()).1)
        XCTAssertTrue(target.cue(camera: pose(x: -1)).0.contains("right"))
        XCTAssertTrue(target.cue(camera: pose(y: 0.4)).0.contains("Lower"))
        XCTAssertTrue(target.cue(camera: pose(degrees: 30)).0.contains("right"))
        let json = """
        {"format":"sjel-walk/1","source":"combined","primary":"reference","floor":-1,"worldHash":"sample",
         "roomFromMap":[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],
         "targets":[{"label":"table","stand":[0,0,0],"aim":[0,0,-2],"angles":1}]}
        """
        let guide = try JSONDecoder().decode(WalkGuide.self, from: Data(json.utf8))
        XCTAssertTrue(guide.valid)
        XCTAssertEqual(guide.targets.first?.aim, target.aim)
        try FileManager.default.createDirectory(at: temp.appending(path: "walk"), withIntermediateDirectories: false)
        try guide.request(files: VaultFiles(root: temp), folder: "walk", photos: 17)
        let data = try Data(contentsOf: temp.appending(path: "walk/walk-request.json"))
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(request["photos"] as? Int, 17)
        XCTAssertEqual(request["primary"] as? String, "reference")
        let plan = SavedRoomScan.FloorPlan(minX: -2, maxX: 2, minZ: -3, maxZ: 1,
            widthCM: 400, depthCM: 400, heightCM: 250, walls: [], doors: [], windows: [], objects: [])
        let content = VStack {
            PhoneFloorPlanCanvas(plan: plan, target: target).frame(height: 200)
            WalkDirections(target: target, floor: -1)
        }.frame(width: 320)
        let image = try XCTUnwrap(ImageRenderer(content: content).uiImage)
        XCTAssertGreaterThan(image.size.height, 200)
        let shot = XCTAttachment(image: image)
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testIntrinsicsScaleWithTheSavedImage() {
        let matrix = simd_float3x3(columns: ([1400, 0, 0], [0, 1410, 0], [959.5, 719.5, 1]))
        let full = CameraIntrinsics(arKit: matrix, width: 1920, height: 1440)
        XCTAssertEqual(full.cx, 960, "ARKit counts from the pixel centre, Nerfstudio from the corner")
        XCTAssertEqual(full.fitted(longSide: 1920), full)
        XCTAssertEqual(full.fitted(longSide: 4000), full)
        let half = full.fitted(longSide: 960)
        XCTAssertEqual(half, CameraIntrinsics(fx: 700, fy: 705, cx: 480, cy: 360, width: 960, height: 720))
    }

    func testTransformsUseRowsAndNerfstudioKeys() throws {
        let intrinsics = CameraIntrinsics(fx: 1, fy: 2, cx: 3, cy: 4, width: 5, height: 6)
        let frame = NerfstudioTransforms.Frame(filePath: "images/frame_00000.jpg", pose: pose(x: 7, y: 8, z: 9, degrees: 90), intrinsics: intrinsics)
        let data = try NerfstudioTransforms(frames: [frame], hasPoints: true).encoded()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["camera_model"] as? String, "OPENCV")
        XCTAssertEqual(json["ply_file_path"] as? String, "points.ply")
        let first = try XCTUnwrap((json["frames"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["file_path"] as? String, "images/frame_00000.jpg")
        XCTAssertEqual(["fl_x", "fl_y", "cx", "cy", "w", "h"].map { first[$0] as? Double }, [1, 2, 3, 4, 5, 6])
        let rows = try XCTUnwrap(first["transform_matrix"] as? [[Double]])
        XCTAssertEqual(rows.map { $0[3] }, [7, 8, 9, 1])
        XCTAssertEqual(rows[3], [0, 0, 0, 1])
        XCTAssertEqual(rows[0][2], 1, accuracy: 1e-6, "a quarter turn around y maps z to x")

        let empty = try NerfstudioTransforms(frames: [], hasPoints: false).encoded()
        XCTAssertFalse(String(decoding: empty, as: UTF8.self).contains("ply_file_path"))
    }

    func testDepthUnprojectsAlongTheCameraAxisAndSkipsUncertainSamples() throws {
        let intrinsics = CameraIntrinsics(fx: 100, fy: 100, cx: 100, cy: 100, width: 200, height: 200)
        let camera = pose(x: 1, y: 2, z: 3, degrees: 90)
        var grid = DepthGrid(width: 20, height: 20, depth: Array(repeating: 2, count: 400), confidence: Array(repeating: 2, count: 400))
        let points = grid.unproject(intrinsics: intrinsics, pose: camera)
        XCTAssertEqual(points.count, 25)
        for point in points {
            // The camera looks along -z, which the quarter turn points at -x.
            XCTAssertEqual(point.position.x, -1, accuracy: 1e-5)
            let pixel = try XCTUnwrap(intrinsics.pixel(of: point.position, pose: camera))
            XCTAssertEqual(pixel.x, point.x, accuracy: 1)
            XCTAssertEqual(pixel.y, point.y, accuracy: 1)
        }
        XCTAssertGreaterThan(try XCTUnwrap(points.first).position.y, 2, "the first image row is above the camera axis")

        grid = DepthGrid(width: 20, height: 20, depth: Array(repeating: 2, count: 400), confidence: Array(repeating: 1, count: 400))
        XCTAssertTrue(grid.unproject(intrinsics: intrinsics, pose: camera).isEmpty)
        grid = DepthGrid(width: 20, height: 20, depth: Array(repeating: .nan, count: 400), confidence: Array(repeating: 2, count: 400))
        XCTAssertTrue(grid.unproject(intrinsics: intrinsics, pose: camera).isEmpty)
    }

    func testSeedCloudKeepsOnePointPerVoxelUpToTheLimit() {
        func point(_ x: Float) -> SeedPoint { SeedPoint(position: [x, 0.001, 0.001], color: [1, 2, 3]) }
        var cloud = SeedCloud(limit: 2)
        cloud.insert(point(0.001))
        cloud.insert(point(0.019))
        cloud.insert(point(-0.001))
        XCTAssertEqual(cloud.points.map(\.position.x), [0.001, -0.001])
        cloud.insert(point(0.5))
        XCTAssertEqual(cloud.points.count, 2)
        var other = SeedCloud()
        other.insert(point(.nan))
        other.insert(point(.infinity))
        XCTAssertTrue(other.points.isEmpty)

        let ply = SeedCloud.ply(cloud.points)
        let header = Data("end_header\n".utf8)
        let body = ply[ply.range(of: header)!.upperBound...]
        XCTAssertEqual(body.count, 2 * 15)
        XCTAssertEqual(Array(body.suffix(3)), [1, 2, 3])
        XCTAssertTrue(String(decoding: ply.prefix(80), as: UTF8.self).contains("element vertex 2\n"))
    }

    // MARK: Alignment

    private func moved(_ elements: [UUID: simd_float4x4], by move: simd_float4x4) -> [UUID: simd_float4x4] {
        elements.mapValues { move * $0 }
    }

    /// Walls and objects of a room of 4 by 3 m around `x`.
    private func room(x: Float, count: Int = 6) -> [UUID: simd_float4x4] {
        let places: [(Float, Float, Float)] = [(-2, 0, 90), (2, 0, 90), (0, -1.5, 0), (0, 1.5, 0), (1, 1, 30), (-1, 0.5, 10)]
        return Dictionary(uniqueKeysWithValues: places.prefix(count).map { (UUID(), pose(x: x + $0.0, y: 1.2, z: $0.1, degrees: $0.2)) })
    }

    private func assertMaps(_ alignment: RoomAlignment, _ move: simd_float4x4, file: StaticString = #filePath, line: UInt = #line) {
        let point = SIMD4<Float>(3, 1, -2, 1)
        let expected = move * point
        let actual = alignment.transform * SIMD4<Double>(point)
        for axis in 0..<3 { XCTAssertEqual(actual[axis], Double(expected[axis]), accuracy: 0.01, file: file, line: line) }
    }

    func testAlignmentRecoversOneMoveForAllRooms() throws {
        let move = pose(x: 1.5, y: 0.1, z: -4, degrees: 37)
        let rooms = [room(x: 0), room(x: 5)]
        let structure = rooms.reduce(into: [:]) { $0.merge(moved($1, by: move)) { a, _ in a } }
        let alignment = try XCTUnwrap(RoomAlignment.solve(rooms: rooms, structure: structure))
        assertMaps(alignment, move)
        XCTAssertEqual(alignment.matched, 12)
        XCTAssertEqual(alignment.agreeing, 12)
        XCTAssertEqual(alignment.worstElementOffset, 0, accuracy: 0.001)
        XCTAssertTrue(alignment.fitsAllRooms)
        XCTAssertEqual(alignment.columnMajor.count, 16)
        XCTAssertEqual(alignment.columnMajor[12], 1.5, accuracy: 0.01, "the shift is in the last column")
        XCTAssertNoThrow(try RoomCaptureManifest(flat: "F", stamp: "S", device: "D", frame_count: 1, has_depth: true,
                                                 room_from_capture: alignment.columnMajor))
    }

    func testAlignmentIgnoresRebuiltElements() throws {
        let move = pose(x: -2, z: 1, degrees: -80)
        let source = room(x: 0)
        var structure = moved(source, by: move)
        let ids = source.keys.sorted { $0.uuidString < $1.uuidString }
        structure[ids[0]] = pose(x: 40, z: 40)
        // Same place, but the wall faces the other way.
        structure[ids[1]] = structure[ids[1]]! * pose(degrees: 180)
        structure[ids[2]] = nil
        structure[UUID()] = pose(x: 9)
        let alignment = try XCTUnwrap(RoomAlignment.solve(rooms: [source], structure: structure))
        assertMaps(alignment, move)
        XCTAssertEqual(alignment.matched, 5)
        XCTAssertEqual(alignment.agreeing, 4)
        XCTAssertGreaterThan(alignment.worstElementOffset, 30, "the element the builder put elsewhere counts")
        XCTAssertTrue(alignment.fitsAllRooms)
    }

    func testAlignmentReportsRoomsThatMovedApartAndTakesTheMajority() throws {
        let large = room(x: 0), small = room(x: 5, count: 3)
        let move = pose(x: 1, degrees: 10)
        let structure = moved(large, by: move).merging(moved(small, by: pose(x: 0.3) * move)) { a, _ in a }
        let alignment = try XCTUnwrap(RoomAlignment.solve(rooms: [large, small], structure: structure))
        assertMaps(alignment, move)
        XCTAssertFalse(alignment.fitsAllRooms)
        XCTAssertEqual(alignment.worstRoomOffset, 0.3, accuracy: 0.01)
        XCTAssertEqual(alignment.worstElementOffset, 0.3, accuracy: 0.01)
    }

    func testAlignmentWithOneOrNoMatch() throws {
        let one = room(x: 0, count: 1)
        let move = pose(x: 2, z: 2, degrees: 45)
        assertMaps(try XCTUnwrap(RoomAlignment.solve(rooms: [one], structure: moved(one, by: move))), move)
        XCTAssertNil(RoomAlignment.solve(rooms: [one], structure: room(x: 0)))
        XCTAssertNil(RoomAlignment.solve(rooms: [], structure: [:]))
    }

    // MARK: Recording to disk

    private func image(width: Int = 192, height: Int = 144, luma: UInt8 = 81, cb: UInt8 = 90, cr: UInt8 = 240) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &created)
        let buffer = try XCTUnwrap(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        memset(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!, Int32(luma), CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * height)
        let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
        for index in 0..<(CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * height / 2) { chroma[index] = index % 2 == 0 ? cb : cr }
        return buffer
    }

    private func frame(segment: Int, x: Float = 0, depth: Bool = true, width: Int = 192, height: Int = 144) throws -> RecordedFrame {
        let copy = try XCTUnwrap(image(width: width, height: height).copied())
        return RecordedFrame(
            segment: segment, image: copy,
            intrinsics: CameraIntrinsics(fx: 150, fy: 150, cx: 96, cy: 72, width: width, height: height),
            pose: pose(x: x),
            depth: depth ? DepthGrid(width: 16, height: 12, depth: Array(repeating: 2, count: 192), confidence: Array(repeating: 2, count: 192)) : nil,
            featurePoints: depth ? [] : [[x, 0, -1], [0, 0, 5]]
        )
    }

    private func names(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    func testFinishWritesTheContractAndDropsDiscardedRooms() async throws {
        let store = CaptureStore(root: temp.appending(path: "Captures", directoryHint: .isDirectory))
        let writer = RoomCaptureWriter(in: temp)
        for (index, segment) in [0, 0, 1, 2].enumerated() {
            let added = try await writer.add(frame(segment: segment, x: Float(index)), index: index).get()
            XCTAssertTrue(added)
        }
        await writer.discard(1)
        let late = try await writer.add(frame(segment: 1), index: 4).get()
        XCTAssertFalse(late, "a photo that arrives after the discard is dropped")

        // Segment 2 was cancelled without a discard, so it is not in the list.
        let count = try await writer.finish(
            segments: [0], flat: "Test Flat", stamp: "2026-01-02_0304", device: "iPhone0,0",
            roomFromCapture: RoomCaptureManifest.identity, alignmentError: 0.07, store: store
        )
        XCTAssertEqual(count, 2)
        let folder = store.root.appending(path: "Rooms/Test Flat/2026-01-02_0304")
        XCTAssertEqual(try names(folder), ["capture.json", "images", "points.ply", "transforms.json"])
        XCTAssertEqual(try names(folder.appending(path: "images")), ["frame_00000.jpg", "frame_00001.jpg"])
        let manifest = try JSONDecoder().decode(RoomCaptureManifest.self, from: Data(contentsOf: folder.appending(path: "capture.json")))
        XCTAssertEqual(manifest.frame_count, 2)
        XCTAssertTrue(manifest.has_depth)
        XCTAssertEqual(manifest.alignment_error_m, 0.07)
        XCTAssertEqual(manifest.stamp, "2026-01-02_0304")
        let transforms = try JSONDecoder().decode(NerfstudioTransforms.self, from: Data(contentsOf: folder.appending(path: "transforms.json")))
        XCTAssertEqual(transforms.frames.map(\.file_path), ["images/frame_00000.jpg", "images/frame_00001.jpg"])
        XCTAssertEqual(transforms.ply_file_path, "points.ply")
        // Full-range BT.601 for (81, 90, 240) is red.
        let ply = try Data(contentsOf: folder.appending(path: "points.ply"))
        let color = Array(ply.suffix(3))
        XCTAssertGreaterThan(color[0], 220)
        XCTAssertLessThan(color[1], 30)
        XCTAssertTrue(try store.root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        XCTAssertEqual(try names(temp), ["Captures"], "the temporary recording moved")
    }

    func testPhotosAreScaledWithTheirIntrinsics() async throws {
        let store = CaptureStore(root: temp.appending(path: "Captures", directoryHint: .isDirectory))
        let writer = RoomCaptureWriter(in: temp)
        _ = try await writer.add(frame(segment: 0, width: 3840, height: 2880), index: 0).get()
        _ = try await writer.finish(segments: [0], flat: "F", stamp: "S", device: "D",
                                    roomFromCapture: RoomCaptureManifest.identity, alignmentError: 0.07, store: store)
        let folder = store.root.appending(path: "Rooms/F/S")
        let transforms = try JSONDecoder().decode(NerfstudioTransforms.self, from: Data(contentsOf: folder.appending(path: "transforms.json")))
        let saved = try XCTUnwrap(transforms.frames.first)
        XCTAssertEqual([saved.w, saved.h], [1920, 1440])
        XCTAssertEqual(saved.fl_x, 75)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(folder.appending(path: saved.file_path) as CFURL, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 1920)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 1440)
    }

    func testFeaturePointsReplaceMissingDepth() async throws {
        let store = CaptureStore(root: temp.appending(path: "Captures", directoryHint: .isDirectory))
        let writer = RoomCaptureWriter(in: temp)
        _ = try await writer.add(frame(segment: 0, depth: false), index: 0).get()
        _ = try await writer.finish(segments: [0], flat: "F", stamp: "S", device: "D",
                                    roomFromCapture: RoomCaptureManifest.identity, alignmentError: 0.07, store: store)
        let folder = store.root.appending(path: "Rooms/F/S")
        let manifest = try JSONDecoder().decode(RoomCaptureManifest.self, from: Data(contentsOf: folder.appending(path: "capture.json")))
        XCTAssertFalse(manifest.has_depth)
        let ply = String(decoding: try Data(contentsOf: folder.appending(path: "points.ply")).prefix(80), as: UTF8.self)
        XCTAssertTrue(ply.contains("element vertex 1\n"), "the point behind the camera has no colour and is left out")
    }

    func testNoPhotosAndFailedInstallsLeaveNothingBehind() async throws {
        let store = CaptureStore(root: temp.appending(path: "Captures", directoryHint: .isDirectory))
        let writer = RoomCaptureWriter(in: temp)
        _ = try await writer.add(frame(segment: 0), index: 0).get()
        let none = try await writer.finish(segments: [], flat: "F", stamp: "S", device: "D",
                                           roomFromCapture: RoomCaptureManifest.identity, alignmentError: 0.07, store: store)
        XCTAssertEqual(none, 0)
        XCTAssertEqual(try names(temp), [])

        XCTAssertThrowsError(try store.install(temp.appending(path: "missing"), kind: "Rooms", owner: "F", stamp: "S",
                                               manifestName: "capture.json", manifest: Data()))
        XCTAssertTrue(store.list().isEmpty)
        XCTAssertEqual(try names(store.root.appending(path: "Rooms")), [])
    }

    func testStaleRecordingsAreRemovedAndFreshOnesStay() async throws {
        let writer = RoomCaptureWriter(in: temp)
        _ = try await writer.add(frame(segment: 0), index: 0).get()
        try FileManager.default.createDirectory(at: temp.appending(path: "other"), withIntermediateDirectories: true)
        RoomCaptureWriter.removeStaleRecordings(in: temp)
        XCTAssertEqual(try names(temp).count, 2)
        RoomCaptureWriter.removeStaleRecordings(in: temp, now: .now + RoomCaptureWriter.staleAfter + 60)
        XCTAssertEqual(try names(temp), ["other"])
        _ = try await writer.add(frame(segment: 0), index: 1).get()
        await writer.removeAll()
        XCTAssertEqual(try names(temp), ["other"])
    }

    func testNewRoomsLeaveOutLoadedOnesAfterARemoval() {
        // Two rooms loaded from an earlier scan, two scanned now.
        var rooms: [(name: String, segment: Int?)] = [("Old A", nil), ("Old B", nil), ("New A", 1), ("New B", 2)]
        func new() -> [String] { RoomScanView.scannedNow(rooms, segment: \.segment).map(\.name) }
        XCTAssertEqual(new(), ["New A", "New B"])
        rooms.removeLast()
        XCTAssertEqual(new(), ["New A"], "a count of 2 would include Old B")
        rooms.append(("Retake", 3))
        XCTAssertEqual(new(), ["New A", "Retake"])
        rooms.removeFirst()
        XCTAssertEqual(new(), ["New A", "Retake"])
        rooms.removeLast(2)
        XCTAssertEqual(new(), [])
    }

    // MARK: Items and storage

    @MainActor
    private func itemScan(_ store: CaptureStore, vault: Vault) throws -> (model: ObjectScanModel, images: URL, checkpoint: URL) {
        let model = ObjectScanModel(store: store)
        model.configure(item: "Desk Lamp", vault: vault)
        let (images, checkpoint) = try model.makeWorkFolder()
        try Data("not a photo".utf8).write(to: images.appending(path: "1.heic"))
        return (model, images, checkpoint)
    }

    @MainActor
    func testAFailedModelBuildKeepsThePhotos() async throws {
        let store = CaptureStore(root: temp.appending(path: "Captures", directoryHint: .isDirectory))
        let vault = Vault()
        let scan = try itemScan(store, vault: vault)
        await scan.model.reconstruct(images: scan.images, checkpoint: scan.checkpoint)
        XCTAssertEqual(scan.model.phase, .done)
        XCTAssertTrue(scan.model.status.contains("1 photos kept"), scan.model.status)
        XCTAssertEqual(store.list().map(\.isComplete), [true])
        XCTAssertFalse(FileManager.default.fileExists(atPath: scan.images.deletingLastPathComponent().path))
    }

    @MainActor
    func testAFailedSaveKeepsThePhotosAndTheModelForARetry() async throws {
        let store = CaptureStore(root: temp.appending(path: "Captures", directoryHint: .isDirectory))
        let vault = Vault()
        let scan = try itemScan(store, vault: vault)
        // No vault folder is picked in the test app, and the model file is missing, so the save fails.
        let missing = temp.appending(path: "missing.usdz")
        scan.model.pendingModel = .init(name: "missing.usdz", url: missing, day: "2026-01-02", dimensionsCM: nil)
        await scan.model.retrySave()
        XCTAssertEqual(scan.model.phase, .saveFailed)
        XCTAssertTrue(scan.model.status.contains("1 photos kept"), scan.model.status)
        XCTAssertNotNil(scan.model.pendingModel)
        await scan.model.retrySave()
        scan.model.cancel()
        XCTAssertEqual(store.list().map(\.isComplete), [true], "a second failure and leaving keep the one capture")
    }

    @MainActor
    func testLeavingDuringTheSaveKeepsThePhotosAndTheModel() async throws {
        let root = temp.appending(path: "Vault", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("SJEL_VAULT", root.path, 1)
        defer { unsetenv("SJEL_VAULT") }
        let store = CaptureStore(root: temp.appending(path: "Captures", directoryHint: .isDirectory)), vault = Vault()
        let scan = try itemScan(store, vault: vault), file = temp.appending(path: "Desk.usdz")
        try Data("model".utf8).write(to: file)
        scan.model.pendingModel = .init(name: "Desk.usdz", url: file, day: "2026-01-02", dimensionsCM: (24, 18, 48))
        let server = SampleRecordServer(), records = temp.appending(path: "Records", directoryHint: .isDirectory)
        // The owner leaves while the web app is asked.
        vault.gear = GearModel(RecordStore(server: URL(string: "https://sjel.example")!, folder: records) { request in
            await scan.model.cancel()
            return try await server.send(request)
        }, read: Vault.gearReader(root))
        await scan.model.retrySave()
        XCTAssertEqual(scan.model.phase, .done, scan.model.status)
        let saved = try XCTUnwrap(server.state.withLock { $0.records.first })
        XCTAssertEqual(saved.name, "Desk Lamp")
        XCTAssertEqual(server.state.withLock { $0.records.count }, 1)
        XCTAssertEqual(saved.fields["width_cm"]?.text, "24")
        XCTAssertEqual(saved.fields["depth_cm"]?.text, "18")
        XCTAssertEqual(saved.fields["height_cm"]?.text, "48")
        XCTAssertEqual(store.list().map(\.isComplete), [true])
        let found = FileManager.default.enumerator(atPath: root.path)?.compactMap { $0 as? String }.filter { $0.hasSuffix("Desk.usdz") }
        XCTAssertEqual(found?.count, 1)
    }

    @MainActor
    func testLeavingAnUnfinishedCaptureDeletesThePhotos() throws {
        let store = CaptureStore(root: temp.appending(path: "Captures", directoryHint: .isDirectory))
        let vault = Vault()
        let scan = try itemScan(store, vault: vault)
        scan.model.cancel()
        XCTAssertTrue(store.list().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: scan.images.path))
    }


    func testItemPhotosMoveListAndDelete() throws {
        let store = CaptureStore(root: temp.appending(path: "Captures", directoryHint: .isDirectory))
        let work = temp.appending(path: "work", directoryHint: .isDirectory)
        let images = work.appending(path: "Images", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        for name in ["1.heic", "2.heic"] { try Data(count: 5000).write(to: images.appending(path: name)) }

        XCTAssertEqual(try store.keepItemPhotos(images, item: "Desk Lamp", stamp: "2026-01-02_0304"), 2)
        XCTAssertEqual(try names(work), [])
        let folder = store.root.appending(path: "Items/Desk Lamp/2026-01-02_0304")
        XCTAssertEqual(try names(folder), ["Images", "item.json"])
        let manifest = try JSONDecoder().decode(ItemCaptureManifest.self, from: Data(contentsOf: folder.appending(path: "item.json")))
        XCTAssertEqual(manifest, ItemCaptureManifest(item: "Desk Lamp", stamp: "2026-01-02_0304", image_count: 2))

        let incomplete = store.root.appending(path: "Rooms/Flat/2026-01-03_0000/images", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: incomplete, withIntermediateDirectories: true)
        let captures = store.list()
        XCTAssertEqual(captures.map(\.owner), ["Flat", "Desk Lamp"])
        XCTAssertEqual(captures.map(\.isComplete), [false, true])
        XCTAssertGreaterThanOrEqual(captures[1].bytes, 10_000)

        try store.delete(captures[1])
        XCTAssertEqual(store.list().map(\.owner), ["Flat"])
        XCTAssertEqual(try names(store.root.appending(path: "Items")), [])
    }
}
