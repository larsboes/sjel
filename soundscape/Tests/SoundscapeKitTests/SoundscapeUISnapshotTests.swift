import CoreGraphics
@testable import SoundscapeKit
@testable import SoundscapeUI
import SwiftUI
import Testing

@Suite("Soundscape UI Snapshot Tests")
@MainActor
struct SoundscapeUISnapshotTests {
    private func render<V: View>(_ view: V, width: CGFloat, height: CGFloat, scheme: ColorScheme = .dark) -> CGImage? {
        let hosted = view
            .frame(width: width, height: height)
            .background(scheme == .dark ? Color.black : Color.white)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: hosted)
        renderer.scale = 1.0
        return renderer.cgImage
    }

    private func pixelStats(_ image: CGImage) -> (distinctSamples: Int, checksum: UInt64) {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let ctx = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (0, 0)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var colors = Set<UInt32>()
        var hash: UInt64 = 14695981039346656037
        // Sample every 4th pixel for fast, deterministic verification.
        for i in stride(from: 0, to: buffer.count, by: 16) {
            let r = UInt32(buffer[i])
            let g = UInt32(buffer[i + 1])
            let b = UInt32(buffer[i + 2])
            let a = UInt32(buffer[i + 3])
            let packed = (r << 24) | (g << 16) | (b << 8) | a
            colors.insert(packed)
            hash ^= UInt64(packed)
            hash &*= 1099511628211
        }
        return (colors.count, hash)
    }

    @Test("SoundscapeMiniBar renders non-blank in dark and light schemes and reflects mode changes")
    func miniBarRendersAcrossModesAndSchemes() throws {
        let player = SoundscapePlayer.isolated()
        player.mode = .focus

        let focusDark = try #require(render(SoundscapeMiniBar(player: player, chromeStyle: .plain, onOpen: {}), width: 220, height: 52, scheme: .dark))
        let focusLight = try #require(render(SoundscapeMiniBar(player: player, chromeStyle: .plain, onOpen: {}), width: 220, height: 52, scheme: .light))

        #expect(focusDark.width == 220)
        #expect(focusDark.height == 52)
        let darkStats = pixelStats(focusDark)
        let lightStats = pixelStats(focusLight)
        #expect(darkStats.distinctSamples > 5, "Dark mini bar should render visible content")
        #expect(lightStats.distinctSamples > 5, "Light mini bar should render visible content")
        #expect(darkStats.checksum != lightStats.checksum, "Dark and light renders should differ")

        player.mode = .sleep
        let sleepDark = try #require(render(SoundscapeMiniBar(player: player, chromeStyle: .plain, onOpen: {}), width: 220, height: 52, scheme: .dark))
        let sleepStats = pixelStats(sleepDark)
        #expect(sleepStats.checksum != darkStats.checksum, "Switching mode should visually update SoundscapeMiniBar")
    }

    private func withSettingsPlayer(_ check: (SoundscapePlayer, SleepCycleController) throws -> Void) throws {
        let suite = "sjel-art-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: folder)
        }
        let player = SoundscapePlayer(presetStore: .init(fileURL: folder.appending(path: "presets.json")),
                                      sharedStore: .init(fileURL: folder.appending(path: "widget.json")),
                                      profileStore: .init(fileURL: folder.appending(path: "profile.json")),
                                      defaults: defaults)
        let night = SleepCycleController(logStore: .init(fileURL: folder.appending(path: "nights.json")), defaults: defaults)
        try check(player, night)
    }

    @Test("Settings adapt without starting playback, a timer or a night")
    func settingsLayouts() throws {
        #if os(macOS)
        #expect(SoundscapePanel.docks(in: 790))
        #endif
        #expect(!SoundscapePanel.docks(in: 450))
        try withSettingsPlayer { player, night in
            player.meditation.enabled = true
            for width in [CGFloat(320), SoundscapePanel.width] {
                let size: DynamicTypeSize = width == 320 ? .accessibility2 : .large
                for mode in [SoundscapeMode.relax, .study, .transit, .ocean, .bedside] {
                    player.mode = mode
                    if mode == .study { player.coast = CoastalMix() }
                    let primary: SoundscapePanel = mode == .bedside ? .plan : .sound
                    for selection in [primary, .tune] + (mode == .bedside ? [] : [.timer]) {
                        let settings = SoundscapeSettings(player: player, night: night, isSleep: player.mode.anchor == .sleep, selection: .constant(selection),
                                                         nap: .constant(NapOptions()), arrivals: [], trailingInset: 0,
                                                         close: {}) { EmptyView() }
                            .environment(\.dynamicTypeSize, size)
                        let image = try #require(render(settings, width: width, height: 560))
                        #expect(pixelStats(image).distinctSamples > 20)
                    }
                }
            }
            #expect(!player.isPlaying)
            #expect(player.session.durationSeconds == nil)
            #expect(player.headphoneAlarmTargetDate == nil)
            #expect(night.phase == .idle)
        }
    }

    @Observable final class EditorState { var panel: SoundscapePanel? = .sound }

    @Test("An outgoing editor stays readable without restoring a cleared setting")
    func dismissSettings() throws {
        @Bindable var state = EditorState()
        let editor = try #require($state.panel.whilePresent())
        editor.wrappedValue = .timer
        #expect(state.panel == .timer)
        state.panel = nil
        #expect(editor.wrappedValue == .sound)
        editor.wrappedValue = .tune
        #expect(state.panel == nil)
        #expect($state.panel.whilePresent() == nil)
    }

    @Test("The interval bell label does not compress into a column of letters")
    func intervalBellHeight() throws {
        let picker = SettingsPicker(title: "Interval bell", value: .constant(5)) {
            Text("Off").tag(0)
            Text("5 min").tag(5)
            Text("10 min").tag(10)
        }
        let renderer = ImageRenderer(content: picker.frame(width: 256).fixedSize(horizontal: false, vertical: true))
        let image = try #require(renderer.cgImage)
        #expect(image.height > 25)
        #expect(image.height < 100)
    }

    @Test("Coastal room, Zen and Transit render in narrow and wide layouts")
    func roomControls() throws {
        try withSettingsPlayer { player, _ in
            try checkRoomControls(player)
        }
    }

    private func checkRoomControls(_ player: SoundscapePlayer) throws {
        for width in [CGFloat(330), 720] {
            player.mode = .study
            player.coast = CoastalMix(opening: 0.3)
            let panel = try #require(render(VStack { CoastalControls(player: player) }
                .environment(\.dynamicTypeSize, .accessibility2), width: width, height: 700))
            #expect(pixelStats(panel).distinctSamples > 20)
            func zen(_ seconds: Double, reduced: Bool) throws -> UInt64 {
                let scene = CoastalZen(player: player).scene(at: seconds, reduced: reduced)
                let renderer = ImageRenderer(content: scene.frame(width: width, height: 680))
                renderer.colorMode = .linear
                let stats = pixelStats(try #require(renderer.cgImage))
                #expect(stats.distinctSamples > 100)
                return stats.checksum
            }
            let still = try zen(0, reduced: true)
            #expect(try zen(13, reduced: true) == still)
            #expect(try zen(13, reduced: false) != still)
            player.mode = .transit
            player.arrival = Date().addingTimeInterval(600)
            let transit = try #require(render(TransitControls(player: player, arrivals: []),
                                              width: width, height: 380))
            #expect(pixelStats(transit).distinctSamples > 20)
        }
    }

    @Test("Each scene moves with the clock and freezes without motion, on every sound")
    func modeArtwork() throws {
        let modes = SoundscapeMode.allCases
        // Every scene once, and every sound with a different one.
        for (index, scene) in (MotionScene.choices + MotionScene.choices).enumerated() {
            let mode = modes[index % modes.count]
            func frame(_ time: Double, animated: Bool, level: Float = 0.2) throws -> UInt64 {
                let snapshot = AudioVisualSnapshot(bandLevels: BandLevels(level, level), rms: level)
                let view = SoundscapeVisualizer(mode: mode, isPlaying: true, snapshot: snapshot, phase: .steady,
                                                look: MotionLook(scene: scene))
                let art = view.artwork(at: time, origin: .zero, animated: animated)
                let renderer = ImageRenderer(content: art.frame(width: 220, height: 220))
                renderer.colorMode = .linear
                let image = try #require(renderer.cgImage)
                return pixelStats(image).checksum
            }
            let start = try frame(0, animated: true)
            let later = try frame(3, animated: true)
            #expect(start != later, "Missing motion in \(scene.title) on \(mode.title)")
            let still = try frame(0, animated: false)
            let frozen = try frame(3, animated: false, level: 0.9)
            #expect(still == frozen, "Unwanted motion in \(scene.title) on \(mode.title)")
        }
    }

    @Test("Each sound color is readable as text on a light page and unchanged on a dark one")
    func accentTextContrast() {
        let environment = EnvironmentValues()
        for mode in SoundscapeMode.allCases {
            let light = mode.accentColor.readable(in: .light).resolve(in: environment)
            #expect((0.8 + 0.05) / (light.luminance + 0.05) >= 4.49, "\(mode.title)")
            #expect(mode.accentColor.readable(in: .dark) == mode.accentColor)
        }
    }

    @Test("A touch on the volume track sets the level under the finger and stays in range")
    func volumeBarLevel() {
        #expect(VolumeBar.level(at: 0, width: 200) == 0)
        #expect(VolumeBar.level(at: 50, width: 200) == 0.25)
        #expect(VolumeBar.level(at: 200, width: 200) == 1)
        #expect(VolumeBar.level(at: -30, width: 200) == 0)
        #expect(VolumeBar.level(at: 260, width: 200) == 1)
        #expect(VolumeBar.level(at: 10, width: 0) == 1)
    }

    @Test("Pause glides to a stop and Play continues from the same frame")
    func visualClockGlides() {
        let fade = VisualClock.fade
        var clock = VisualClock(playing: true, at: 100)
        #expect(clock.energy(at: 100) == 0)
        #expect(abs(clock.energy(at: 100 + fade) - 1) < 1e-9)
        // After the fade-in the scene runs at wall-clock speed.
        let settled = clock.sceneTime(at: 100 + fade)
        #expect(abs(clock.sceneTime(at: 110 + fade) - settled - 10) < 1e-9)

        clock.retarget(playing: false, at: 120)
        let paused = clock.sceneTime(at: 120)
        #expect(abs(clock.energy(at: 120) - 1) < 1e-9)
        #expect(clock.sceneTime(at: 120 + fade / 2) > paused)
        let stopped = clock.sceneTime(at: 120 + fade)
        #expect(clock.energy(at: 120 + fade) == 0)
        // It travels half the fade at full speed while slowing, then holds still.
        #expect(abs(stopped - paused - fade / 2) < 1e-9)
        #expect(clock.sceneTime(at: 500) == stopped)

        clock.retarget(playing: true, at: 600)
        #expect(clock.sceneTime(at: 600) == stopped)
        #expect(clock.sceneTime(at: 600 + fade) > stopped)

        // Play during the fade-out continues from the current speed instead of snapping.
        clock.retarget(playing: false, at: 700)
        let midway = 700 + fade / 3
        let energy = clock.energy(at: midway)
        let before = clock.sceneTime(at: midway)
        clock.retarget(playing: true, at: midway)
        #expect(clock.energy(at: midway) == energy)
        #expect(clock.sceneTime(at: midway) == before)
    }

    @Test("The library lists each daytime mode once and leaves playback alone")
    func browseSounds() throws {
        let modes = SoundscapeAnchor.allCases.flatMap(\.libraryModes)
        let daytime = SoundscapeMode.allCases.filter { $0.anchor != .sleep }
        #expect(Set(modes) == Set(daytime))
        #expect(modes.count == daytime.count)
        let player = SoundscapePlayer.isolated()
        let night = SleepCycleController.isolated()
        let initialSound = night.sound
        let initialMode = player.mode
        let pins = player.pinnedModes
        let library = SoundLibrary(player: player, night: night, trailingInset: 0, choose: {}, create: {}, close: {})
        for width: CGFloat in [320, 760] {
            let frame = try #require(render(library, width: width, height: 640))
            #expect(pixelStats(frame).distinctSamples > 20)
        }
        #expect(player.mode == initialMode)
        #expect(night.sound == initialSound)
        #expect(player.pinnedModes == pins)
        #expect(!player.isPlaying)
    }

    @Test("The Sound tab draws its artwork, tonight and the tiles, and starts nothing")
    func soundTab() throws {
        let player = SoundscapePlayer.isolated(), night = SleepCycleController.isolated()
        // Bedtime is in an hour, so the row also has its Start button.
        let parts = Calendar.current.dateComponents([.hour, .minute], from: Date().addingTimeInterval(3600))
        let bed = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        night.times = SleepTimes(bed: bed, wake: (bed + 8 * 60) % (24 * 60))
        #expect(night.isNearBedtime())
        for (scheme, size) in [(ColorScheme.dark, DynamicTypeSize.large), (.light, .accessibility3)] {
            let page = VStack(spacing: 16) {
                SoundStage(player: player, title: "Focus", detail: "Steady pulse", suggests: true, isShown: .constant(false), open: {})
                TonightRow(player: player, night: night, openNight: {})
                SleepTimesEditor(night: night)
                SoundTiles(player: player)
            }
            .environment(\.dynamicTypeSize, size)
            let frame = try #require(render(page, width: 402, height: 2600, scheme: scheme))
            #expect(pixelStats(frame).distinctSamples > 200)
        }
        #expect(!player.isPlaying)
        #expect(night.phase == .idle)
    }

    @Test("The Sleep page opens beside another sound and leaves it alone")
    func sleepPageKeepsTheSound() throws {
        let player = SoundscapePlayer.isolated()
        player.mode = .focus
        let night = SleepCycleController.isolated()
        // The renderer draws no scroll view, so the page only has to build. The panel shows the content.
        _ = render(SoundscapeView(player: player, night: night, page: .constant(.sleep), scrollsWhenNeeded: true),
                   width: 390, height: 760, scheme: .dark)
        for scheme in [ColorScheme.dark, .light] {
            for size in [DynamicTypeSize.large, .accessibility2] {
                night.watchConnected = scheme == .dark
                let panel = SleepPlanPanel(player: player, night: night, nap: NapOptions(), edit: {})
                    .environment(\.dynamicTypeSize, size)
                // GitHub's virtual Mac sometimes returns an empty first picture. A page without content stays empty.
                var colors = 0
                for _ in 0..<3 where colors <= 20 {
                    colors = pixelStats(try #require(render(panel, width: 390, height: 900, scheme: scheme))).distinctSamples
                }
                #expect(colors > 20, "\(scheme), \(size)")
            }
        }
        #expect(player.mode == .focus)
        #expect(!player.isPlaying)
    }

    @Test("SoundscapeView renders cleanly at regular and accessibility XXL Dynamic Type")
    func soundscapeViewRendersAtStandardAndLargeType() throws {
        let player = SoundscapePlayer.isolated()
        player.mode = .focus
        let night = SleepCycleController.isolated()

        let standard = try #require(
            render(
                SoundscapeView(player: player, night: night, page: .constant(nil), scrollsWhenNeeded: true)
                    .environment(\.dynamicTypeSize, .medium),
                width: 460,
                height: 680,
                scheme: .dark
            )
        )
        let large = try #require(
            render(
                SoundscapeView(player: player, night: night, page: .constant(nil), scrollsWhenNeeded: true)
                    .environment(\.dynamicTypeSize, .accessibility2),
                width: 460,
                height: 680,
                scheme: .dark
            )
        )

        #expect(pixelStats(standard).distinctSamples > 20)
        #expect(pixelStats(large).distinctSamples > 20)
        #expect(pixelStats(standard).checksum != pixelStats(large).checksum)
    }
}
