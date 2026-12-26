#if os(macOS)
import XCTest
@testable import SoundscapeKit

final class PlaybackHandoffTests: XCTestCase {
    @MainActor
    private func player(in folder: URL, defaults: UserDefaults) -> SoundscapePlayer {
        SoundscapePlayer(
            presetStore: .init(fileURL: folder.appending(path: "presets.json")),
            sharedStore: .init(fileURL: folder.appending(path: "widget.json")),
            profileStore: .init(fileURL: folder.appending(path: "profile.json")),
            defaults: defaults
        )
    }

    @MainActor
    func testNaturePresetRestoresDetailOnlyForItsMode() throws {
        let suite = "sjel-nature-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testSuite(suite)))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: folder)
        }
        let first = player(in: folder, defaults: defaults)
        first.mode = .ocean
        first.layerMix.detail = .foam
        first.layerMix.amRateHz = 9
        first.saveCurrentPreset(name: "Shore")
        first.seedCustomMixFromCurrentModeIfNeeded()
        XCTAssertEqual(first.layerMix.detail, .foam)
        first.mode = .rain
        XCTAssertNil(first.layerMix.detail)
        XCTAssertFalse(first.layerMix.isCustomActive)
        XCTAssertEqual(first.layerMix.amRateHz, 9)

        let second = player(in: folder, defaults: defaults)
        second.applyPreset(try XCTUnwrap(second.customPresets.first))
        XCTAssertEqual(second.mode, .ocean)
        XCTAssertEqual(second.layerMix.detail, .foam)
        second.mode = .forest
        XCTAssertNil(second.layerMix.detail)
    }

    @MainActor
    func testSavedMomentRestoresBlendButNotTheTimerOrDisabledLayers() throws {
        let suite = "sjel-moment-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testSuite(suite)))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: folder)
        }
        let first = player(in: folder, defaults: defaults)
        first.mode = .study
        first.saveCurrentPreset(name: "Ordinary")
        var held = try XCTUnwrap(first.customPresets.first)
        XCTAssertNil(held.moment)
        held.name = "Rain at dusk"
        var blend = SoundscapeLayerMix(isCustomActive: true, rain: 0.65)
        blend.binauralEnabled = true
        blend.amEnabled = true
        held.moment = .init(chord: 2, layers: blend)
        first.applyPreset(held)
        XCTAssertFalse(first.layerMix.binauralEnabled)
        XCTAssertFalse(first.layerMix.amEnabled)
        first.saveCurrentPreset(name: held.name)
        first.mode = .sleep
        XCTAssertNil(first.heldChord)

        let second = player(in: folder, defaults: defaults)
        XCTAssertEqual(second.customPresets.count, 2)
        second.applyPreset(try XCTUnwrap(second.customPresets.first))
        XCTAssertEqual(second.mode, .study)
        XCTAssertEqual(second.heldChord, 2)
        XCTAssertEqual(second.layerMix.rain, 0.65)
        XCTAssertFalse(second.isPlaying)
        XCTAssertNil(second.session.durationSeconds)
        second.applyPreset(try XCTUnwrap(second.customPresets.last))
        XCTAssertNil(second.heldChord)
    }

    @MainActor
    func testMutedBlindComparisonLeavesTimerAndPlayCountAlone() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SJEL_TEST_AUDIO_OUTPUT"] == "1",
                          "Requires a Mac audio output.")
        let suite = "sjel-comparison-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testSuite(suite)))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        let host = player(in: folder, defaults: defaults)
        defer {
            host.comparison.close()
            defaults.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: folder)
        }
        host.mode = .focus
        host.volume = 0
        host.coast = CoastalMix()
        let timer = host.session
        await host.prepareComparison()
        let pair = try XCTUnwrap(host.comparison.pair)
        let candidate = try XCTUnwrap(pair.variants.firstIndex { $0 != SoundscapeMode.focus.defaultParams })
        host.chooseComparison(candidate)
        XCTAssertFalse(host.personalProfile.canUndoComparison(for: .focus))
        for index in 0...1 {
            host.audition(index)
            XCTAssertEqual(host.comparison.current, index)
            try await Task.sleep(for: .seconds(13))
            XCTAssertTrue(host.comparison.played.contains(index))
        }
        host.chooseComparison(candidate)
        XCTAssertTrue(host.personalProfile.canUndoComparison(for: .focus))
        host.undoComparison()
        XCTAssertEqual(host.session, timer)
        XCTAssertFalse(host.isPlaying)
        XCTAssertEqual(host.personalProfile.totalSessions, 0)
        XCTAssertFalse(host.personalProfile.canUndoComparison(for: .focus))
    }

    @MainActor
    func testMutedMoveThroughBoundStreamsAndTransitDelay() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SJEL_TEST_AUDIO_OUTPUT"] == "1",
                          "Requires a Mac audio output.")
        let suite = "sjel-transfer-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testSuite(suite)))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let first = player(in: folder, defaults: defaults)
        let second = player(in: folder, defaults: defaults)
        let sender = PlaybackLink(), receiver = PlaybackLink()
        XCTAssertTrue(sender.responds(to: NSSelectorFromString("userActivity:didReceiveInputStream:outputStream:")))
        defer {
            sender.cancel()
            receiver.cancel()
            first.pause()
            second.pause()
            defaults.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: folder)
        }
        first.volume = 0
        second.volume = 0
        first.mode = .transit
        first.startTimedSession(minutes: 25)
        first.scheduleHeadphoneAlarm(minutes: 90)
        let alarm = try XCTUnwrap(first.headphoneAlarmTargetDate)
        let end = try XCTUnwrap(first.sessionEndDate)
        first.arrival = Date().addingTimeInterval(90)
        first.arrival = first.arrival?.addingTimeInterval(600)
        XCTAssertEqual(first.sessionEndDate, end)
        XCTAssertEqual(first.headphoneAlarmTargetDate, alarm)
        XCTAssertNil(first.surrenderPlayback())
        XCTAssertTrue(first.isPlaying)
        first.cancelHeadphoneAlarm()
        first.mode = .study
        XCTAssertNil(first.arrival)
        first.coast = CoastalMix(opening: 0.41)
        first.toggleHold()
        first.saveCurrentPreset(name: "Window")
        XCTAssertEqual(first.customPresets.first?.coast, first.coast)
        let held = try XCTUnwrap(first.heldChord)

        func pipe() throws -> (InputStream, OutputStream) {
            var input: InputStream?
            var output: OutputStream?
            Stream.getBoundStreams(withBufferSize: 256, inputStream: &input, outputStream: &output)
            return (try XCTUnwrap(input), try XCTUnwrap(output))
        }
        let (inA, outB) = try pipe()
        let (inB, outA) = try pipe()
        sender.configure(source: true, player: first) { true }
        receiver.configure(source: false, player: second) { true }
        sender.open(UnopenedStreams(input: inA, output: outA))
        receiver.open(UnopenedStreams(input: inB, output: outB))
        XCTAssertTrue(receiver.needsConfirmation)
        XCTAssertTrue(first.isPlaying)
        XCTAssertFalse(second.isPlaying)
        receiver.accept()
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(first.isPlaying)
        XCTAssertTrue(second.isPlaying, receiver.message ?? "No playback")
        XCTAssertEqual(second.mode, .study)
        XCTAssertEqual(second.heldChord, held)
        XCTAssertEqual(second.coast, first.coast)
        XCTAssertEqual(second.volume, 0)
        XCTAssertEqual(try XCTUnwrap(second.sessionEndDate).timeIntervalSince(end), 0, accuracy: 0.25)
        XCTAssertEqual(second.personalProfile.totalSessions, 0)
        XCTAssertFalse(second.canReceivePlayback)
        XCTAssertTrue(sender.message?.contains("paused") == true, sender.message ?? "Missing acknowledgement")
    }

    @MainActor
    func testReceiverProtectsSleepAndAlarmsAndRejectsReplay() throws {
        let suite = "sjel-receiver-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testSuite(suite)))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: folder)
        }
        let target = player(in: folder, defaults: defaults)
        target.mode = .sleep
        target.receiveSharedMode(.focus)
        XCTAssertEqual(target.mode, .sleep)
        XCTAssertFalse(target.canReceivePlayback)
        target.mode = .study
        target.scheduleHeadphoneAlarm(minutes: 90)
        XCTAssertFalse(target.canReceivePlayback)
        target.cancelHeadphoneAlarm()
        target.visualsActive = false
        XCTAssertFalse(target.canTransfer)
        XCTAssertFalse(target.canReceivePlayback)
        target.visualsActive = true
        XCTAssertTrue(target.canReceivePlayback)
        let packet = SessionTransfer(id: UUID(), capturedAt: Date(), mode: .focus, params: .init(),
                                     layers: .init(), coast: nil, cursor: .init(), heldChord: nil,
                                     session: .init(), arrival: nil, volume: 0)
        defaults.set([packet.id.uuidString: packet.capturedAt], forKey: "soundscape.receivedSessions")
        XCTAssertFalse(target.receivePlayback(packet))
        XCTAssertFalse(target.isPlaying)
    }

    @MainActor
    func testMutedPlayerHandoff() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SJEL_TEST_AUDIO_OUTPUT"] == "1",
                          "Requires a Mac audio output.")
        let suite = "sjel-player-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testSuite(suite)))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer {
            defaults.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: folder)
        }
        let first = player(in: folder, defaults: defaults)
        first.mode = .focus
        first.volume = 0
        first.startTimedSession(minutes: 2)
        XCTAssertTrue(first.isPlaying)
        let deadline = try XCTUnwrap(first.sessionEndDate)
        first.toggleHold()
        let held = try XCTUnwrap(first.heldChord)
        XCTAssertEqual(first.sessionEndDate, deadline)
        let build = UUID()
        first.prepareForUpdate(build: build)
        first.pause()

        let second = player(in: folder, defaults: defaults)
        XCTAssertEqual(second.volume, 0)
        guard second.volume == 0 else { return }
        second.resumeAfterUpdate(build: build)
        XCTAssertTrue(second.isPlaying)
        XCTAssertEqual(second.mode, .focus)
        XCTAssertEqual(second.heldChord, held)
        second.toggleHold()
        XCTAssertNil(second.heldChord)
        XCTAssertEqual(try XCTUnwrap(second.session.remainingSeconds), 120, accuracy: 3)
        second.pause()
        second.prepareForUpdate(build: build)
        XCTAssertNil(defaults.data(forKey: PlaybackHandoff.key))
    }

    /// Exercise UserDefaults across process exit, not just two players in one test host.
    @MainActor
    func testMutedProcessRestart() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["SJEL_TEST_AUDIO_OUTPUT"] == "1", "Requires a Mac audio output.")
        let key = "SJEL_HANDOFF_TEST_ID"
        if let token = env[key] {
            let phase = try XCTUnwrap(env["SJEL_HANDOFF_PHASE"])
            let build = try XCTUnwrap(UUID(uuidString: token))
            let suite = "sjel-process-\(build.uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: testSuite(suite)))
            let folder = FileManager.default.temporaryDirectory.appending(path: suite)
            let player = player(in: folder, defaults: defaults)
            if phase == "save" {
                player.mode = .focus
                player.volume = 0
                player.startTimedSession(minutes: 2)
                XCTAssertTrue(player.isPlaying)
                player.prepareForUpdate(build: build)
                XCTAssertNotNil(defaults.data(forKey: PlaybackHandoff.key))
            } else {
                XCTAssertEqual(player.volume, 0)
                guard player.volume == 0 else { return }
                XCTAssertFalse(player.isPlaying)
                player.resumeAfterUpdate(build: build)
                XCTAssertEqual(player.isPlaying, phase == "resume")
                if player.isPlaying {
                    XCTAssertEqual(player.mode, .focus)
                    XCTAssertGreaterThan(try XCTUnwrap(player.session.remainingSeconds), 0)
                    player.pause()
                }
                XCTAssertNil(defaults.data(forKey: PlaybackHandoff.key))
            }
            // xctest can exit successfully when a filter matched no tests.
            let marker = folder.appending(path: "phase")
            try Data(phase.utf8).write(to: marker)
            return
        }

        let build = UUID()
        let suite = "sjel-process-\(build.uuidString)"
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer {
            UserDefaults(suiteName: testSuite(suite))?.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: folder)
        }
        let bundle = Bundle(for: PlaybackHandoffTests.self)
        try XCTSkipUnless(bundle.bundleURL.pathExtension == "xctest", "Requires an XCTest bundle.")
        for phase in ["save", "resume", "replay"] {
            let child = Process()
            child.executableURL = URL(filePath: "/usr/bin/xcrun")
            child.arguments = ["xctest", "-XCTest", "SoundscapeKitTests.PlaybackHandoffTests/testMutedProcessRestart", bundle.bundlePath]
            child.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(),
                                 "TMPDIR": NSTemporaryDirectory(), "SJEL_TEST_AUDIO_OUTPUT": "1",
                                 key: build.uuidString, "SJEL_HANDOFF_PHASE": phase]
            try child.run()
            child.waitUntilExit()
            XCTAssertEqual(child.terminationStatus, 0, "Failed handoff phase: \(phase)")
            guard child.terminationStatus == 0 else { return }
            let marker = try String(contentsOf: folder.appending(path: "phase"), encoding: .utf8)
            XCTAssertEqual(marker, phase)
        }
    }

    func testOnlyMatchingUpdateCanConsumeOnce() throws {
        let suite = "sjel-handoff-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testSuite(suite)))
        defer { defaults.removePersistentDomain(forName: testSuite(suite)) }
        let build = UUID()
        let output = MacAudioRoute.Output(device: 42, source: 1, headphones: true)
        let speakers = MacAudioRoute.Output(device: 42, source: 2, headphones: false)
        let now = Date()
        let timed = SoundscapeSession(durationSeconds: 300, elapsedSeconds: 280)
        func save(_ session: SoundscapeSession = SoundscapeSession()) {
            PlaybackHandoff(build: build, capturedAt: now, output: output, mode: .focus,
                            volume: 0.3, session: session).save(to: defaults)
        }
        func take(_ id: UUID? = nil, route: MacAudioRoute.Output? = nil, after: Double = 3) -> PlaybackHandoff? {
            PlaybackHandoff.take(from: defaults, build: id, output: route, now: now.addingTimeInterval(after))
        }

        save(timed)
        let resumed = try XCTUnwrap(take(build, route: output))
        XCTAssertEqual(resumed.session.remainingSeconds, 17)
        XCTAssertEqual(resumed.volume, 0.3)
        XCTAssertNil(take(build, route: output))
        save()
        XCTAssertNil(take(nil, route: output))
        XCTAssertNil(take(build, route: output))
        save()
        XCTAssertNil(take(UUID(), route: output))
        save()
        XCTAssertNil(take(build, route: speakers))
        save()
        XCTAssertNil(take(build))
        save(timed)
        XCTAssertNil(take(build, route: output, after: 20))
        save()
        XCTAssertNil(take(build, route: output, after: PlaybackHandoff.lifetime + 1))
        save(SoundscapeSession(durationSeconds: 300, dawnEnabled: true))
        XCTAssertNil(take(build, route: output))
        save()
        XCTAssertNotNil(take(build, route: output))
    }
}
#endif
