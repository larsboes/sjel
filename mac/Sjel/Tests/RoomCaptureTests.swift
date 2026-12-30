import Foundation
import RealityKit
import RoomsKit
import SjelKit
import Spatial
import SwiftUI
import Testing
@testable import Sjel

struct RoomCaptureTests {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "RoomCaptureTests-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func capture(_ root: URL, _ flat: String, _ stamp: String, manifest: Bool = true, splat: Bool = false) throws {
        let folder = root.appending(path: "Rooms/\(flat)/\(stamp)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if manifest {
            try JSONEncoder().encode(RoomCaptureManifest(flat: flat, stamp: stamp, device: "iPhone", frame_count: 240, has_depth: true))
                .write(to: folder.appending(path: "capture.json"))
        }
        if splat {
            try Data("ply".utf8).write(to: folder.appending(path: "splat.ply"))
            try JSONEncoder().encode(RoomSplatManifest(flat: flat, stamp: stamp, trainer: "test", iterations: 1, splat_count: 9, held_out_psnr: 27.25))
                .write(to: folder.appending(path: "splat.json"))
        }
    }

    @Test func readsCaptureStates() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(RoomCaptureStore.readAll(root: root).isEmpty)
        try capture(root, "Flat", "2026-12-20_1000", splat: true)
        try capture(root, "Flat", "2026-12-21_1000")
        try capture(root, "Flat", "2026-12-22_1000", manifest: false)
        try capture(root, "Flat", "2026-12-19_1000", splat: true)
        try FileManager.default.removeItem(at: root.appending(path: "Rooms/Flat/2026-12-19_1000/splat.ply"))
        let all = RoomCaptureStore.readAll(root: root)
        #expect(all.map(\.stamp) == ["2026-12-22_1000", "2026-12-21_1000", "2026-12-20_1000", "2026-12-19_1000"])
        #expect(all[0].problem != nil && all[0].frameCount == nil)
        #expect(all[1].state == "Recorded, not trained" && all[1].frameCount == 240)
        #expect(all[2].splat?.manifest.splat_count == 9)
        #expect(all[3].splat == nil && all[3].problem != nil)
    }

    @Test func skipsHiddenWorkFolders() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try capture(root, "Flat", "2026-12-21_1000")
        try capture(root, "Flat", ".pull-1")
        try capture(root, ".train-1", "2026-12-21_1000")
        try FileManager.default.createDirectory(at: root.appending(path: ".train-2/dataset"), withIntermediateDirectories: true)
        #expect(RoomCaptureStore.readAll(root: root).map(\.id) == ["Flat/2026-12-21_1000"])
    }

    @Test func readsTheToolReport() {
        let list = #"{"event": "result", "root": "/r", "captures": [{"kind": "item", "item": "Desk", "stamp": "1", "path": "/r/i", "state": "ready", "image_count": 9}, {"kind": "room", "flat": "A", "stamp": "1", "path": "/r/a", "state": "ready", "frame_count": 9, "has_depth": true, "splat": null}, {"kind": "room", "flat": "A", "stamp": "2", "path": "/r/b", "state": "incomplete", "problem": "No capture.json"}]}"#
        #expect(RoomCaptureReport.listed(in: list) == [.init(flat: "A", stamp: "1", state: "ready"),
                                                       .init(flat: "A", stamp: "2", state: "incomplete", problem: "No capture.json")])
        #expect(RoomCaptureReport.listed(in: "no json") == nil)

        let step = #"{"event": "progress", "phase": "train", "done": 70, "total": 700, "splats": 5}"#
        #expect(RoomCaptureReport.progress(of: step) == .init(fraction: 0.1, message: "Training: 70 of 700 · 5 splats"))
        #expect(RoomCaptureReport.progress(of: #"{"event": "progress", "phase": "pull", "done": 0, "total": 0}"#) == .init())
        #expect(RoomCaptureReport.progress(of: "Installed 9 packages") == .init(message: "Installed 9 packages"))
        #expect(RoomCaptureReport.progress(of: list) == .init())

        let pull = #"{"event": "result", "pulled": [{"device": "P", "path": "a"}], "present": [], "failed": [{"device": "P", "path": "c", "problem": "copy stopped"}], "unavailable": [{"device": "Q", "problem": "locked"}]}"#
        #expect(RoomCaptureReport.result(in: step + "\n" + pull) == .init(summary: "1 copied · 0 already on this Mac", warnings: ["c: copy stopped", "Q: locked"]))
        let check = #"{"event": "result", "frame_count": 9, "path_length_m": 2.5, "camera_bounds": [[0, 1], [1, 2]], "scan": null, "warnings": ["Too few frames."]}"#
        #expect(RoomCaptureReport.result(in: check) == .init(summary: "frame count: 9 · path length m: \(2.5.formatted())", warnings: ["Too few frames."]))

        let error = step + "\n" + #"{"event": "error", "error": "It stopped"}"#
        #expect(RoomCaptureReport.result(in: error) == nil)
        #expect(RoomCaptureReport.failure(status: 1, output: error, errors: "uv line") == "It stopped")
        #expect(RoomCaptureReport.failure(status: 3, output: error, errors: "").hasPrefix("It stopped\nWait"))
        #expect(RoomCaptureReport.failure(status: 4, output: error, errors: "").hasPrefix("It stopped\nConnect"))
        #expect(RoomCaptureReport.failure(status: 2, output: "", errors: "usage\nerror: bad value") == "error: bad value")
        #expect(RoomCaptureReport.failure(status: 9, output: "", errors: "").contains("status 9"))
    }

    @Test func runsTheToolAndReportsItsErrors() async throws {
        let repo = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: repo) }
        await #expect(throws: RoomCaptureToolError.self) { try await RoomCaptureTool.run(.list, repo: repo) { _ in } }

        let tool = repo.appending(path: "room-capture")
        try FileManager.default.createDirectory(at: tool, withIntermediateDirectories: true)
        try Data().write(to: tool.appending(path: "room_capture.py"))
        // Stands in for uv and prints its arguments.
        let uv = repo.appending(path: "uv")
        try """
            #!/bin/sh
            echo "$1 $2 $3 $5 $6 $7 $8 $9"
            echo "bad thing" >&2
            case "$6" in
            check) exit 1 ;;
            pull) echo '{"event": "result", "pulled": [], "present": [], "failed": [{"path": "c", "problem": "stopped"}]}'; exit 1 ;;
            esac
            """.write(to: uv, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: uv.path)
        let output = try await RoomCaptureTool.run(.train(flat: "My Flat", stamp: "s"), repo: repo, uv: uv.path) { _ in }
        #expect(output == "run --locked --directory room_capture.py train My Flat s --json")
        let pull = try await RoomCaptureTool.run(.pull, repo: repo, uv: uv.path) { _ in }
        #expect(RoomCaptureReport.result(in: pull)?.warnings == ["c: stopped"])
        do {
            _ = try await RoomCaptureTool.run(.check(flat: "F", stamp: "s"), repo: repo, uv: uv.path) { _ in }
            Issue.record("A failed command must throw")
        } catch { #expect(error.localizedDescription == "bad thing") }
    }

    /// Through the real `uv`: Python stops its child itself, or leaves it behind.
    @Test(.enabled(if: SjelPaths.uv != nil), arguments: [true, false])
    func cancelLeavesNoProcessBehindUv(cleansUp: Bool) async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let marker = folder.appending(path: "cleaned")
        let script = folder.appending(path: "tool.py")
        try """
            import os, pathlib, signal, subprocess, sys
            if sys.argv[1] == "true":
                signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
            child = subprocess.Popen(["/bin/sleep", "60"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                # The test cancels after this line, so it is inside the block that cleans up.
                print(os.getpid(), child.pid, flush=True)
                child.wait()
            finally:
                child.terminate()
                child.wait()
                pathlib.Path(sys.argv[2]).touch()
            """.write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(filePath: try #require(SjelPaths.uv))
        process.arguments = ["run", "--no-project", script.path, "\(cleansUp)", marker.path]
        let (lines, continuation) = AsyncStream.makeStream(of: String.self)
        let task = Task { try await RoomCaptureTool.run(process) { continuation.yield($0) } }
        var pids: [pid_t] = []
        for await line in lines {
            pids = line.split(separator: " ").compactMap { pid_t($0) }
            if pids.count == 2 { break }
        }
        #expect(pids.allSatisfy { kill($0, 0) == 0 })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        // A process that ended still answers to its own number until launchd collects it. A running one stays longer than this.
        let end = ContinuousClock.now + .seconds(5)
        while pids.contains(where: { kill($0, 0) == 0 }), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(pids.allSatisfy { kill($0, 0) != 0 })
        #expect(kill(-process.processIdentifier, 0) != 0)
        #expect(FileManager.default.fileExists(atPath: marker.path) == cleansUp)
    }

    /// The trainer is a child of a child. Cancel must stop it too.
    @Test func cancelStopsTheWholeProcessTree() async throws {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", "/bin/sh -c 'echo $$; sleep 60; true'; true"]
        let (lines, continuation) = AsyncStream.makeStream(of: String.self)
        let task = Task { try await RoomCaptureTool.run(process) { continuation.yield($0) } }
        var iterator = lines.makeAsyncIterator()
        let child = try #require(await iterator.next().flatMap { pid_t($0) })
        #expect(kill(child, 0) == 0)
        let clock = ContinuousClock()
        let start = clock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.now - start < .seconds(10))
        #expect(kill(child, 0) != 0)
    }

    @MainActor
    @Test func modelFollowsACommand() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try capture(root, "Flat", "2026-12-21_1000")
        let model = RoomCaptureModel(root: root) { command, line in
            switch command {
            case .list: return #"{"event":"result","captures":[{"flat":"Flat","stamp":"2026-12-21_1000","state":"ready"},{"flat":"Flat","stamp":"2026-12-22_0900","state":"on iPhone"}]}"#
            case .pull: throw RoomCaptureToolError(errorDescription: "No iPhone found.")
            default:
                line(#"{"event":"progress","phase":"prepare","done":1,"total":2}"#)
                return #"{"event":"result","warnings":["Poor alignment"]}"#
            }
        }
        model.start(.list)
        await model.finish()
        #expect(model.captures.map(\.stamp) == ["2026-12-21_1000"])
        #expect(model.remote.map(\.stamp) == ["2026-12-22_0900"])
        model.start(.pull)
        await model.finish()
        #expect(model.error == "No iPhone found." && model.running == nil)
        model.start(.check(flat: "Flat", stamp: "2026-12-21_1000"))
        await model.finish()
        #expect(model.error == nil && model.results["Flat/2026-12-21_1000"]?.warnings == ["Poor alignment"] && model.log.count == 1)
    }

    @MainActor
    @Test func refreshSkipsTrainingAndRetriesOnlySync() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let flat = "North Wing", stamp = "2026-10-12_1215"
        try capture(root, flat, stamp, splat: true)
        let ready = root.appending(path: "online")
        let model = RoomCaptureModel(root: root) { command, _ in
            if command == .refresh(flat: flat) {
                #expect(!FileManager.default.fileExists(atPath: ready.path))
                #expect(command.arguments == ["refresh", "--pull", "--json", "--", flat])
                return #"{"event":"result","unchanged":"2026-10-12_1215","trained":false,"pull":{"pulled":[],"present":[{}]}}"#
            }
            #expect(command.arguments == ["--flat=\(flat)", "--stamp", stamp, "--write"])
            guard FileManager.default.fileExists(atPath: ready.path) else {
                throw RoomCaptureToolError(errorDescription: "Offline")
            }
            return ""
        }
        model.start(.refresh(flat: flat))
        model.start(.list)
        await model.finish()
        #expect(model.error == "Offline")
        #expect(model.refresh?.synced == false)
        #expect(model.refresh?.result.summary == "No changes. Skipped training.")
        let panel = RoomCapturesPanel(model: model, flat: flat, stamp: stamp) { _ in }
            .frame(width: 264).fixedSize(horizontal: false, vertical: true)
        let snapshot = try #require(ImageRenderer(content: panel).cgImage)
        #expect(snapshot.width == 264 && snapshot.height > 200)
        try Data().write(to: ready)
        model.start(.sync(flat: flat, stamp: stamp))
        await model.finish()
        #expect(model.refresh?.synced == true && model.error == nil)
    }

    @MainActor
    @Test func refreshSyncsOnlyAVerifiedLocalResult() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let flat = "Flat", stamp = "2026-10-12_1215"
        let report = #"{"event":"result","flat":"Flat","stamp":"2026-10-12_1215","splat_count":9,"pull":{"pulled":[{}]}}"#
        #expect(RoomCaptureReport.refresh(in: report, flat: "Other") == nil)
        let model = RoomCaptureModel(root: root) { command, _ in
            if command == .refresh(flat: flat) { return report }
            #expect(command == .sync(flat: flat, stamp: stamp))
            #expect(FileManager.default.fileExists(atPath: root.appending(path: "Rooms/\(flat)/\(stamp)/splat.ply").path))
            return ""
        }
        model.start(.refresh(flat: flat))
        await model.finish()
        #expect(model.refresh == nil && model.error != nil)
        try capture(root, flat, stamp, splat: true)
        model.start(.refresh(flat: flat))
        await model.finish()
        #expect(model.refresh?.result.summary == "1 copied · 9 splats")
        #expect(model.refresh?.synced == true)
    }

    @MainActor
    @Test func cancelledRefreshDoesNotSend() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = RoomCaptureModel(root: root) { command, _ in
            #expect(command == .refresh(flat: "Flat"))
            try await Task.sleep(for: .seconds(30))
            return ""
        }
        model.start(.refresh(flat: "Flat"))
        model.cancel()
        await model.finish()
        #expect(model.refresh == nil && model.error == nil && model.running == nil)
    }

    // MARK: Own items

    @Test func listsLinkedObjectsWithAndWithoutModel() throws {
        let position = Point3D(x: 1, y: 0.3, z: 1)
        let volume = DetectedObjectVolume(sourceID: "a", center: position, extents: Size3D(width: 1, height: 0.6, depth: 2),
                                          pose: Pose3D(position: position, rotation: .identity))
        let geometry = RoomGeometry(widthCM: 400, depthCM: 300, doorCount: 0, wallCount: 4, detectedObjects: ["a": volume])
        func object(_ id: String, _ source: String?) -> ScanObject {
            ScanObject(id: id, category: "Bed", confidence: "high", dimensions_m: [1, 0.6, 2], source_id: source)
        }
        func item(_ name: String, _ object: String, model: Bool) -> GearItem {
            GearItem(SharedRecord(id: name, name: name, revision: "1", fields: ["scan_object": .text("Flat/s/\(object)")]),
                     modelURL: model ? URL(filePath: "/\(name) 2026-12-22.usdz") : nil)
        }
        let turnID = "Flat/s/Bed0|White bed 2026-12-22.usdz"
        let entries = OwnItemEntry.entries(
            flat: "Flat", stamp: "s", objects: [object("Bed0", "a"), object("Bed1", "b"), object("Bed2", nil), object("Bed3", "a")],
            items: [item("White bed", "Bed0", model: true), item("Lost", "Bed1", model: true), item("Unscanned", "Bed2", model: false)],
            geometry: geometry, turns: [turnID: 3])
        #expect(entries.map(\.name) == ["White bed", "Lost", "Unscanned"])
        guard case .placed(let placement) = entries[0].state else { Issue.record("Not placed"); return }
        #expect(placement.id == turnID && placement.extraTurns == 3 && placement.volume == volume)
        #expect(entries[1].state == .noPosition && entries[2].state == .noModel)
    }

    @Test func keepsTheRotationChoice() throws {
        let suite = "RoomCaptureTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(OwnItemTurns.rotate("a", in: defaults) == ["a": 1])
        _ = OwnItemTurns.rotate("a", in: defaults)
        _ = OwnItemTurns.rotate("a", in: defaults)
        #expect(OwnItemTurns.read(defaults) == ["a": 3])
        #expect(OwnItemTurns.rotate("a", in: defaults).isEmpty)
        #expect(OwnItemPose.automaticTurns(modelWidth: 2, modelDepth: 1, boxWidth: 0.9, boxDepth: 2.1) == 1)
        #expect(OwnItemPose.automaticTurns(modelWidth: 1, modelDepth: 2, boxWidth: 0.9, boxDepth: 2.1) == 0)
        #expect(OwnItemPose.automaticTurns(modelWidth: 1, modelDepth: 1, boxWidth: 1, boxDepth: 1) == 0)
    }

    @Test func walkStaysInTheRoom() {
        let bounds = BoundingBox(min: [-1, 0, -1], max: [1, 2.5, 1])
        var walk = WalkCamera(in: bounds)
        #expect(walk.position == [0, 1.6, 0])
        walk.pitch = 1
        walk.move(forward: 0.5, right: 0.25, within: bounds)
        #expect(simd_distance(walk.position, [0.25, 1.6, -0.5]) < 1e-5)
        walk.move(forward: 10, right: 0, within: bounds)
        #expect(walk.position.z == -1)
        walk.look(dx: .pi / 2 / 0.004, dy: 10_000)
        #expect(abs(walk.yaw - .pi / 2) < 1e-4 && walk.pitch < .pi / 2)
    }

    // MARK: Item rebuild

    @Test func storesTheDetailedModelOnce() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let items = root.appending(path: "Atlas/Items")
        let assets = items.appending(path: "Assets/Desk")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try Data("phone".utf8).write(to: assets.appending(path: "Desk 2026-12-22.usdz"))
        let built = root.appending(path: "model.usdz")
        try Data("mac".utf8).write(to: built)

        let stored = try ItemRebuild.store(built, item: "Desk", day: "2026-12-22", vault: root)
        #expect(stored.lastPathComponent == "Desk 2026-12-22_detailed.usdz")
        let desk = SharedRecord(id: "d", name: "Desk", revision: "1")
        #expect(GearItem.all([desk], vault: root).first?.modelURL?.lastPathComponent == stored.lastPathComponent)

        try Data("second".utf8).write(to: built)
        #expect(throws: ItemRebuildError.alreadyExists(stored.lastPathComponent)) {
            try ItemRebuild.store(built, item: "Desk", day: "2026-12-22", vault: root)
        }
        #expect(try Data(contentsOf: stored) == Data("mac".utf8))
        #expect(ItemRebuild.day(Date(timeIntervalSince1970: 1_798_068_600), timeZone: try #require(TimeZone(identifier: "Europe/Berlin"))) == "2026-12-24")
    }

    @Test func findsTheNewestCompleteItemCapture() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        for (stamp, complete) in [("2026-12-20_0900", true), ("2026-12-21_0900", true), ("2026-12-22_0900", false)] {
            let folder = root.appending(path: "Items/Desk/\(stamp)")
            try FileManager.default.createDirectory(at: folder.appending(path: "Images"), withIntermediateDirectories: true)
            if complete {
                try JSONEncoder().encode(ItemCaptureManifest(item: "Desk", stamp: stamp, image_count: 40)).write(to: folder.appending(path: "item.json"))
            }
        }
        #expect(ItemCapture.newest(for: "Desk", root: root)?.stamp == "2026-12-21_0900")
        #expect(ItemCapture.newest(for: "Lamp", root: root) == nil)
    }
}
