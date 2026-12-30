#if os(macOS)
import AppKit
import IOKit
@testable import SoundscapeKit
@testable import SoundscapeUI
import SwiftUI
import XCTest

@MainActor
final class MotionSceneTests: XCTestCase {
    private static let moving = MotionScene.allCases.filter { $0 != .original }
    private static let levels = AudioVisualSnapshot(bands: [0.10, 0.16, 0.14, 0.09, 0.06, 0.04, 0.02, 0.01], rms: 0.2)

    private func picture(_ scene: MotionScene, phase: Double, size: CGSize, dark: Bool = true, mode: SoundscapeMode = .focus,
                         look: MotionLook = MotionLook(), scale: CGFloat = 1) throws -> CGImage {
        var look = look
        look.scene = scene
        let art = MotionArtwork(look: look, mode: mode, dark: dark,
                                field: MotionField(phase: phase, density: look.density, snapshot: Self.levels, response: look.reaction),
                                energy: 1, progress: nil, breathScale: nil, focus: nil)
            .frame(width: size.width, height: size.height)
            .background(MotionArtwork.ground(dark: dark))
        let renderer = ImageRenderer(content: art)
        renderer.scale = scale
        return try XCTUnwrap(renderer.cgImage)
    }

    private func bytes(_ image: CGImage) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(data: &buffer, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }

    /// The mean difference of two pictures in steps of 0...255.
    private func difference(_ a: CGImage, _ b: CGImage) throws -> Double {
        let left = try bytes(a), right = try bytes(b)
        return zip(left, right).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(left.count)
    }

    func testEachSceneMovesAndClosesItsLoopWithoutASeam() throws {
        let size = CGSize(width: 240, height: 320)
        for scene in Self.moving {
            // One frame before the end, the first frame and the one after it.
            let frame = 1 / (MotionPace.loop * 30)
            let last = try picture(scene, phase: 1 - frame, size: size)
            let first = try picture(scene, phase: 0, size: size)
            let next = try picture(scene, phase: frame, size: size)
            let later = try picture(scene, phase: 0.3, size: size)
            let step = try difference(first, next)
            XCTAssertGreaterThan(try difference(first, later), 0.5, scene.title)
            XCTAssertLessThan(try difference(last, first), max(step * 2, 0.05), "\(scene.title) jumps at the end of the loop")
        }
    }

    /// Nothing that starts again may be visible at that moment.
    func testPartsStartAgainOutOfSight() {
        for density in [0.0, 0.5, 1] {
            for step in 0..<2000 {
                let field = MotionField(phase: Double(step) / 2000, density: density)
                let next = MotionField(phase: Double(step + 1) / 2000, density: density)
                for i in 0..<field.dotCount where abs(field.dot(i).x - next.dot(i).x) > 0.5 {
                    XCTAssertGreaterThan(field.dot(i).x, 1.05)
                    XCTAssertLessThan(next.dot(i).x, -0.05)
                }
                for i in 0..<MotionField.streams where next.flowHead(stream: i) < field.flowHead(stream: i) {
                    XCTAssertGreaterThan(field.flowHead(stream: i), 1 + MotionField.tail - 0.02)
                }
            }
        }
        XCTAssertTrue(MotionArtwork.light(head: 1 + MotionField.tail, peak: 1).allSatisfy { $0.alpha < 0.001 })
    }

    func testStreamLightKeepsItsStopsInOrder() {
        for step in 0...400 {
            let head = Double(step) / 400 * (1 + MotionField.tail)
            let stops = MotionArtwork.light(head: head, peak: 1)
            XCTAssertEqual(stops.map(\.at), stops.map(\.at).sorted())
            XCTAssertTrue(stops.allSatisfy { (0...1).contains($0.at) && (0...1).contains($0.alpha) })
        }
    }

    func testFlowLinesNeverCross() {
        let loud = AudioVisualSnapshot(bands: [Float](repeating: 1, count: 8), rms: 1)
        for phase in stride(from: 0.0, to: 1, by: 0.05) {
            let field = MotionField(phase: phase, density: 1, snapshot: loud, response: 1)
            for s in stride(from: 0.0, through: 1, by: 0.1) {
                let angles = (0...180).map { field.flowAngle(start: 2 * .pi * Double($0) / 180, s: s) }
                XCTAssertTrue(zip(angles, angles.dropFirst()).allSatisfy { $0 < $1 }, "phase \(phase), s \(s)")
            }
        }
    }

    func testAChangeOfSpeedGoesOnFromTheSamePicture() {
        var pace = MotionPace(speed: 0.2)
        let before = pace.phase(at: 40)
        pace.setSpeed(1, at: 40)
        XCTAssertEqual(pace.phase(at: 40), before, accuracy: 1e-9)
        XCTAssertGreaterThan(pace.phase(at: 41), before)
        // Hours later it is still inside the loop.
        XCTAssertTrue((0..<1).contains(pace.phase(at: 1e6)))
    }

    /// Photosensitive viewers: nothing may brighten and darken three times a second.
    func testNothingFlashes() throws {
        XCTAssertLessThan(Double(MotionField.beats) * MotionPace.rate(1) / MotionPace.loop, 1)
        let size = CGSize(width: 120, height: 160)
        let look = MotionLook(density: 1, speed: 1, reaction: 1)
        for scene in Self.moving {
            // The mean brightness over three seconds at the highest speed, ten frames a second.
            let light = try (0..<30).map { frame -> Double in
                let phase = 0.2 + Double(frame) / 10 * MotionPace.rate(1) / MotionPace.loop
                let data = try bytes(try picture(scene, phase: phase, size: size, look: look))
                return data.reduce(0.0) { $0 + Double($1) } / Double(data.count) / 255
            }
            XCTAssertLessThan(light.max()! - light.min()!, 0.02, scene.title)
        }
    }

    func testValuesAnswerToTheSoundOnlyAsFarAsAsked() {
        XCTAssertEqual(MotionField(phase: 0, density: 0.5, snapshot: Self.levels, response: 0).bass, 0)
        let half = MotionField(phase: 0, density: 0.5, snapshot: Self.levels, response: 0.5)
        let full = MotionField(phase: 0, density: 0.5, snapshot: Self.levels, response: 1)
        XCTAssertGreaterThan(full.bass, half.bass)
        let wrong = MotionField(phase: 0, density: 7, snapshot: AudioVisualSnapshot(bands: [9, -3], rms: 9), response: 9)
        XCTAssertLessThanOrEqual(wrong.band(0), 1)
        XCTAssertEqual(wrong.band(1), 0)
        XCTAssertGreaterThan(MotionField(phase: 0, density: 1).dotCount, MotionField(phase: 0, density: 0).dotCount)
        XCTAssertEqual(MotionField(phase: 0, density: 1).flowLines % MotionField.streams, 0)
    }

    func testArtworkStandsStillWhenAskedToSaveOrRest() {
        XCTAssertTrue(ArtworkMoves.allowed(visible: true, reduceMotion: false, reducedResources: false, lowPower: false))
        XCTAssertFalse(ArtworkMoves.allowed(visible: false, reduceMotion: false, reducedResources: false, lowPower: false))
        XCTAssertFalse(ArtworkMoves.allowed(visible: true, reduceMotion: true, reducedResources: false, lowPower: false))
        XCTAssertFalse(ArtworkMoves.allowed(visible: true, reduceMotion: false, reducedResources: true, lowPower: false))
        XCTAssertFalse(ArtworkMoves.allowed(visible: true, reduceMotion: false, reducedResources: false, lowPower: true))
    }

    func testAStillSceneIgnoresTimeAndSound() throws {
        for scene in Self.moving {
            func still(_ time: Double, _ snapshot: AudioVisualSnapshot) throws -> CGImage {
                let view = SoundscapeVisualizer(mode: .focus, isPlaying: true, snapshot: snapshot, phase: .steady,
                                                look: MotionLook(scene: scene))
                let renderer = ImageRenderer(content: view.artwork(at: time, origin: .zero, animated: false).frame(width: 200, height: 200))
                return try XCTUnwrap(renderer.cgImage)
            }
            XCTAssertEqual(try difference(still(0, AudioVisualSnapshot()), still(33, Self.levels)), 0, scene.title)
        }
    }

    func testThePickerOffersEachSceneOnceWithTheOriginalFirst() {
        for mode in SoundscapeMode.allCases {
            let order = ScenePicker.order(for: mode)
            XCTAssertEqual(order.first, .original)
            XCTAssertEqual(Set(order), Set(MotionScene.allCases))
            XCTAssertEqual(order.count, MotionScene.allCases.count)
            XCTAssertEqual(MotionLook(for: mode).scene, .original, "The original artwork stays the default")
        }
    }

    // MARK: - Pictures and cost, on request

    /// Writes stills of each scene, the picker and the mixer to look at.
    func testWritePictures() throws {
        guard let path = ProcessInfo.processInfo.environment["SJEL_SCENE_DIR"] else {
            throw XCTSkip("Set SJEL_SCENE_DIR to write the pictures.")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ image: CGImage?, _ name: String) throws {
            let data = NSBitmapImageRep(cgImage: try XCTUnwrap(image)).representation(using: .png, properties: [:])
            try XCTUnwrap(data).write(to: folder.appending(path: name + ".png"))
        }
        let modes: [MotionScene: SoundscapeMode] = [.flow: .focus, .arcs: .relax, .rings: .binaural, .drift: .study]
        for scene in Self.moving {
            let mode = try XCTUnwrap(modes[scene])
            for dark in [true, false] {
                let theme = dark ? "dark" : "light"
                try write(picture(scene, phase: 0.137, size: CGSize(width: 390, height: 844), dark: dark, mode: mode, scale: 2),
                          "\(scene.rawValue)-phone-\(theme)")
                try write(picture(scene, phase: 0.137, size: CGSize(width: 1200, height: 760), dark: dark, mode: mode, scale: 2),
                          "\(scene.rawValue)-mac-\(theme)")
            }
        }

        // The settings need a window: `ImageRenderer` draws no scroll view and no slider. A window draws no glass.
        let player = SoundscapePlayer.isolated()
        let night = SleepCycleController.isolated()
        func controls(_ name: String, _ size: CGSize, dark: Bool, _ view: some View) throws {
            let name = "ui-\(name)-\(dark ? "dark" : "light")"
            try write(window(view.environment(\.scenePhase, .active), size: size, dark: dark), name)
        }
        func settings(_ panel: SoundscapePanel) -> some View {
            SoundscapeSettings(player: player, night: night, isSleep: false, selection: .constant(panel), nap: .constant(NapOptions()),
                               arrivals: [], trailingInset: 0, close: {}) { EmptyView() }
        }
        for dark in [true, false] {
            for (scene, mode) in [(MotionScene.flow, SoundscapeMode.focus), (.arcs, .relax), (.rings, .meditate), (.drift, .study)] {
                player.mode = mode
                player.look.scene = scene
                let view = SoundscapeView(player: player, night: night, page: .constant(nil), scrollsWhenNeeded: true)
                for (device, size) in [("phone", CGSize(width: 390, height: 844)), ("mac", CGSize(width: 1200, height: 760))] {
                    let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height)
                        .environment(\.colorScheme, dark ? .dark : .light))
                    renderer.scale = 2
                    try write(renderer.cgImage, "ui-player-\(device)-\(scene.rawValue)-\(dark ? "dark" : "light")")
                }
            }
            player.mode = .focus
            try controls("scene-picker", CGSize(width: 390, height: 760), dark: dark, settings(.scene))
            player.startOwnSound()
            player.own?.noise = 0.3
            player.own?.natureLevel = 0.4
            try controls("mixer", CGSize(width: 390, height: 1000), dark: dark, settings(.sound))
            for name in ["Evening", "Deep blue"] where !player.ownSounds.contains(where: { $0.name == name }) {
                player.saveCurrentPreset(name: name)
            }
            let library = SoundLibrary(player: player, night: night, trailingInset: 0, choose: {}, create: {}, close: {})
            try controls("library", CGSize(width: 390, height: 844), dark: dark, library)
        }
    }

    private func window(_ view: some View, size: CGSize, dark: Bool) -> CGImage? {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(dark ? Color.black : .white))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        defer { window.close() }
        guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: picture)
        return picture.cgImage
    }

    /// Draws each scene in an almost invisible window for some seconds at 30 frames a second.
    /// It prints the processor and graphics time of this process, as a part of one second.
    func testSceneCost() throws {
        guard ProcessInfo.processInfo.environment["SJEL_SCENE_COST"] == "1" else {
            throw XCTSkip("Set SJEL_SCENE_COST=1 to measure the drawing cost.")
        }
        _ = NSApplication.shared
        var cases: [(String, SoundscapeMode, MotionScene)] = [("nothing", .focus, .original)]
        cases += [SoundscapeMode.focus, .study, .ocean, .fireplace].map { ("original \($0.rawValue)", $0, .original) }
        cases += Self.moving.map { ("scene \($0.rawValue)", .focus, $0) }
        for round in 1...2 {
            for (name, mode, scene) in cases {
                let cost = try drawingCost(mode: mode, scene: scene, draws: name != "nothing", seconds: 8)
                print(String(format: "round %d  %-20@ cpu %5.2f %%  gpu %5.2f %%  %.1f fps", round, name as NSString,
                             cost.cpu * 100, cost.gpu * 100, cost.frames))
            }
        }
    }

    @MainActor @Observable final class Beat { var time = 20.0 }

    private struct Stage: View {
        let beat: Beat
        let mode: SoundscapeMode
        let scene: MotionScene
        let draws: Bool

        var body: some View {
            let level = Float(0.15 + 0.05 * sin(beat.time))
            let snapshot = AudioVisualSnapshot(bands: [Float](repeating: level, count: 8), rms: level)
            ZStack {
                MotionArtwork.ground(dark: true)
                if draws {
                    SoundscapeVisualizer(mode: mode, isPlaying: true, snapshot: snapshot, phase: .steady, look: MotionLook(scene: scene))
                        .artwork(at: beat.time, origin: .zero, animated: true)
                }
            }
            .environment(\.colorScheme, .dark)
        }
    }

    private func drawingCost(mode: SoundscapeMode, scene: MotionScene, draws: Bool,
                             seconds: Double) throws -> (cpu: Double, gpu: Double, frames: Double) {
        let beat = Beat()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 760), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: Stage(beat: beat, mode: mode, scene: scene, draws: draws))
        window.orderFrontRegardless()
        defer { window.close() }
        /// Draws for `seconds` and returns the number of frames.
        func play(_ seconds: Double) -> Int {
            let end = Date().addingTimeInterval(seconds)
            var frames = 0
            while Date() < end {
                let next = Date().addingTimeInterval(1.0 / 30)
                beat.time += 1.0 / 30
                frames += 1
                RunLoop.main.run(until: next)
            }
            return frames
        }
        _ = play(1.5)
        let start = (cpu: Self.processorSeconds(), gpu: Self.graphicsSeconds(), at: Date())
        let frames = play(seconds)
        let wall = Date().timeIntervalSince(start.at)
        return ((Self.processorSeconds() - start.cpu) / wall, (Self.graphicsSeconds() - start.gpu) / wall, Double(frames) / wall)
    }

    private static func processorSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// The driver counts the graphics time of each client. Activity Monitor shows the same number.
    private static func graphicsSeconds() -> Double {
        var iterator: io_iterator_t = 0
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively),
                                       &iterator) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(iterator) }
        var total = 0.0
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let creator = property("IOUserClientCreator") as? String, creator.hasPrefix("pid \(getpid()),"),
                  let usage = property("AppUsage") as? [[String: Any]] else { continue }
            total += usage.reduce(0) { $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.doubleValue ?? 0) / 1e9 }
        }
        return total
    }
}
#endif
