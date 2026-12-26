#if os(macOS)
import CoreAudio
#endif
import XCTest
@testable import SoundscapeKit

final class StereoBinauralRouteTests: XCTestCase {
    #if os(macOS)
    func testMacAudioRouteClassificationCoversStereoMonoSpeakerAndUnknown() {
        let headphoneSource: UInt32 = 0x6864_706E
        let internalSpeakerSource: UInt32 = 0x6973_706B

        let wiredStereo = MacAudioRoute.classify(
            name: "External Headphones",
            transport: kAudioDeviceTransportTypeBuiltIn,
            dataSource: headphoneSource,
            channelCount: 2
        )
        XCTAssertTrue(wiredStereo.isHeadphones)
        XCTAssertTrue(wiredStereo.isStereoHeadphones)

        let builtInSpeaker = MacAudioRoute.classify(
            name: "MacBook Pro Speakers",
            transport: kAudioDeviceTransportTypeBuiltIn,
            dataSource: internalSpeakerSource,
            channelCount: 2
        )
        XCTAssertFalse(builtInSpeaker.isHeadphones)
        XCTAssertFalse(builtInSpeaker.isStereoHeadphones)

        let bluetoothStereo = MacAudioRoute.classify(
            name: "WH-1000XM5",
            transport: kAudioDeviceTransportTypeBluetooth,
            dataSource: 0,
            channelCount: 2
        )
        XCTAssertTrue(bluetoothStereo.isHeadphones)
        XCTAssertTrue(bluetoothStereo.isStereoHeadphones)

        let bluetoothMono = MacAudioRoute.classify(
            name: "WH-1000XM5",
            transport: kAudioDeviceTransportTypeBluetooth,
            dataSource: 0,
            channelCount: 1
        )
        XCTAssertTrue(bluetoothMono.isHeadphones)
        XCTAssertFalse(bluetoothMono.isStereoHeadphones)

        let unknownChannels = MacAudioRoute.classify(
            name: "AirPods Pro",
            transport: kAudioDeviceTransportTypeBluetooth,
            dataSource: 0,
            channelCount: 0
        )
        XCTAssertTrue(unknownChannels.isHeadphones)
        XCTAssertFalse(unknownChannels.isStereoHeadphones)

        let bluetoothSpeaker = MacAudioRoute.classify(
            name: "Living Room HomePod",
            transport: kAudioDeviceTransportTypeBluetooth,
            dataSource: 0,
            channelCount: 2
        )
        XCTAssertFalse(bluetoothSpeaker.isHeadphones)
        XCTAssertFalse(bluetoothSpeaker.isStereoHeadphones)

        let monoAccessibility = MacAudioRoute.classify(
            name: "AirPods Pro",
            transport: kAudioDeviceTransportTypeBluetooth,
            dataSource: 0,
            channelCount: 2,
            isMonoAudio: true
        )
        XCTAssertTrue(monoAccessibility.isHeadphones)
        XCTAssertFalse(monoAccessibility.isStereoHeadphones)
    }
    #endif

    func testIOSRouteClassificationUsesSessionChannelsAndMonoAccessibility() {
        let stereoAirPods = SoundscapePlayer.classifyIOSRoute(
            outputName: "AirPods Pro",
            hasHeadphonePort: true,
            isMonoHeadphonePort: false,
            portChannelCount: nil,
            sessionChannelCount: 2
        )
        XCTAssertTrue(stereoAirPods.isHeadphones)
        XCTAssertTrue(stereoAirPods.isStereoHeadphones)

        let monoSession = SoundscapePlayer.classifyIOSRoute(
            outputName: "AirPods Pro",
            hasHeadphonePort: true,
            isMonoHeadphonePort: false,
            portChannelCount: 2,
            sessionChannelCount: 1
        )
        XCTAssertTrue(monoSession.isHeadphones)
        XCTAssertFalse(monoSession.isStereoHeadphones)

        let unknownSession = SoundscapePlayer.classifyIOSRoute(
            outputName: nil,
            hasHeadphonePort: true,
            isMonoHeadphonePort: false,
            portChannelCount: nil,
            sessionChannelCount: 0
        )
        XCTAssertEqual(unknownSession.outputName, "Unknown Output")
        XCTAssertFalse(unknownSession.isStereoHeadphones)

        let hfpHeadset = SoundscapePlayer.classifyIOSRoute(
            outputName: "AirPods Hands-Free",
            hasHeadphonePort: true,
            isMonoHeadphonePort: true,
            portChannelCount: 2,
            sessionChannelCount: 2
        )
        XCTAssertTrue(hfpHeadset.isHeadphones)
        XCTAssertFalse(hfpHeadset.isStereoHeadphones)

        let speaker = SoundscapePlayer.classifyIOSRoute(
            outputName: "Speaker",
            hasHeadphonePort: false,
            isMonoHeadphonePort: false,
            portChannelCount: 2,
            sessionChannelCount: 2
        )
        XCTAssertFalse(speaker.isHeadphones)
        XCTAssertFalse(speaker.isStereoHeadphones)

        let monoAccess = SoundscapePlayer.classifyIOSRoute(
            outputName: "AirPods Pro",
            hasHeadphonePort: true,
            isMonoHeadphonePort: false,
            portChannelCount: 2,
            sessionChannelCount: 2,
            isMonoAudio: true
        )
        XCTAssertTrue(monoAccess.isHeadphones)
        XCTAssertFalse(monoAccess.isStereoHeadphones)
    }

    func testBinauralCarriersStaySeparatedPerChannelAndFadeOutWithoutStoppingBase() {
        XCTAssertFalse(SoundscapeLayerMix().binauralEnabled, "Binaural layer must default to off")

        let sampleRate: Double = 48_000
        let kernel = SoundscapeKernel(sampleRate: Float(sampleRate))
        let mix = SoundscapeLayerMix(
            isCustomActive: true,
            brownNoise: 0.45,
            harmonics: 0.20,
            binauralEnabled: true,
            binauralLevel: 0.9,
            binauralCarrierHz: 200,
            binauralBeatHz: 10
        )

        kernel.updateControl(KernelControlState(
            mode: .focus,
            params: SoundscapeMode.focus.defaultParams,
            volume: 0.85,
            isPlaying: true,
            layerMix: mix,
            isStereoHeadphones: true,
            analysisEnabled: false
        ))

        let block = 4_800 // 0.1 s
        var left = [Float](repeating: 0, count: block)
        var right = [Float](repeating: 0, count: block)

        // Warm up past the 80 ms fade-in, then capture 0.5 s for frequency resolution.
        for _ in 0..<5 {
            kernel.render(left: &left, right: &right, frameCount: block)
        }
        var steadyL: [Float] = []
        var steadyR: [Float] = []
        for _ in 0..<5 {
            kernel.render(left: &left, right: &right, frameCount: block)
            steadyL.append(contentsOf: left)
            steadyR.append(contentsOf: right)
        }

        // L carrier is 195 Hz, R carrier is 205 Hz.
        let leftAt195 = toneMagnitude(steadyL, frequency: 195, sampleRate: sampleRate)
        let leftAt205 = toneMagnitude(steadyL, frequency: 205, sampleRate: sampleRate)
        let rightAt195 = toneMagnitude(steadyR, frequency: 195, sampleRate: sampleRate)
        let rightAt205 = toneMagnitude(steadyR, frequency: 205, sampleRate: sampleRate)

        XCTAssertGreaterThan(leftAt195, 0.04, "Left channel should carry 195 Hz carrier")
        XCTAssertGreaterThan(rightAt205, 0.04, "Right channel should carry 205 Hz carrier")
        XCTAssertGreaterThan(leftAt195, leftAt205 * 8.0, "Left channel should not leak 205 Hz right carrier")
        XCTAssertGreaterThan(rightAt205, rightAt195 * 8.0, "Right channel should not leak 195 Hz left carrier")

        // Switch to a non-stereo / disconnected route: binaural fades out smoothly, base keeps playing.
        kernel.updateControl(KernelControlState(
            mode: .focus,
            params: SoundscapeMode.focus.defaultParams,
            volume: 0.85,
            isPlaying: true,
            layerMix: mix,
            isStereoHeadphones: false,
            analysisEnabled: false
        ))

        var maxTransitionStep: Float = 0
        var prevL = steadyL.last ?? 0
        var prevR = steadyR.last ?? 0
        for _ in 0..<8 {
            kernel.render(left: &left, right: &right, frameCount: block)
            for i in 0..<block {
                maxTransitionStep = max(maxTransitionStep, abs(left[i] - prevL), abs(right[i] - prevR))
                prevL = left[i]
                prevR = right[i]
            }
        }
        XCTAssertLessThan(maxTransitionStep, 0.08, "Binaural fade-out should not click")

        var fadedL: [Float] = []
        var fadedR: [Float] = []
        for _ in 0..<5 {
            kernel.render(left: &left, right: &right, frameCount: block)
            fadedL.append(contentsOf: left)
            fadedR.append(contentsOf: right)
        }

        let faded195 = toneMagnitude(fadedL, frequency: 195, sampleRate: sampleRate)
        let faded205 = toneMagnitude(fadedR, frequency: 205, sampleRate: sampleRate)
        XCTAssertLessThan(faded195, leftAt195 * 0.15, "Left binaural carrier should fade out off stereo headphones")
        XCTAssertLessThan(faded205, rightAt205 * 0.15, "Right binaural carrier should fade out off stereo headphones")

        let baseRMS = sqrt(fadedL.reduce(0.0) { $0 + Double($1 * $1) } / Double(fadedL.count))
        XCTAssertGreaterThan(baseRMS, 0.01, "Base soundscape must stay uninterrupted when binaural fades out")
    }

    @MainActor
    func testPlayerRouteTransitionGatesBinauralAndSpatialReverb() {
        let suiteName = "binaural-route-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: testSuite(suiteName))!
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }

        let player = SoundscapePlayer.isolated(defaults: defaults)
        player.spatialAudioEnabled = true
        player.layerMix.binauralEnabled = true

        player.applyRouteStatus(AudioRouteStatus(outputName: "AirPods Pro", isHeadphones: true, channelCount: 2))
        XCTAssertTrue(player.isBinauralActive)
        XCTAssertFalse(player.spatialAudioActive, "Spatial reverb must bypass while binaural is active to keep L/R pure")

        // Mono headset drops binaural without turning off user preference.
        player.applyRouteStatus(AudioRouteStatus(outputName: "AirPods HFP", isHeadphones: true, channelCount: 1))
        XCTAssertFalse(player.isBinauralActive)
        XCTAssertTrue(player.layerMix.binauralEnabled)

        // Speaker or unknown route disables both binaural and spatial audio.
        player.applyRouteStatus(AudioRouteStatus(outputName: "Built-in Speaker", isHeadphones: false, channelCount: 2))
        XCTAssertFalse(player.isBinauralActive)
        XCTAssertFalse(player.spatialAudioActive)
    }

    private func toneMagnitude(_ samples: [Float], frequency: Double, sampleRate: Double) -> Double {
        let n = Double(samples.count)
        guard n > 0 else { return 0 }
        let omega = 2.0 * Double.pi * frequency / sampleRate
        var real = 0.0
        var imag = 0.0
        for (i, sample) in samples.enumerated() {
            let angle = omega * Double(i)
            real += Double(sample) * cos(angle)
            imag -= Double(sample) * sin(angle)
        }
        return 2.0 * hypot(real, imag) / n
    }
}
