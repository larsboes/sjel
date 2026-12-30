import Foundation
import os
import Synchronization

/// Lock-free telemetry snapshot updated on the audio render thread via `Synchronization.Atomic`.
public struct KernelAudioTelemetry: Sendable, Equatable {
    public let isRenderingActive: Bool
    public let isBinauralActive: Bool
    public let peakLevel: Float
    public let renderedBlocks: UInt64

    public init(
        isRenderingActive: Bool = false,
        isBinauralActive: Bool = false,
        peakLevel: Float = 0,
        renderedBlocks: UInt64 = 0
    ) {
        self.isRenderingActive = isRenderingActive
        self.isBinauralActive = isBinauralActive
        self.peakLevel = peakLevel
        self.renderedBlocks = renderedBlocks
    }
}

/// Musical position, independent of hardware sample rate. Oscillator tails restart on a new device.
package struct MusicPosition: Codable, Equatable, Sendable {
    package var seconds: Double = 0
    package var chord: UInt16 = 0
    package var step: Int = 0
    package var nextStep: Double = 0
    package var seed: UInt32 = 0x517C_C1B7
    package var ocean: Double = 0
    package var swell: Double = 0
    package var breeze: Double = 0
    package var drift: Double = 0

    package init(seconds: Double = 0, chord: UInt16 = 0, step: Int = 0, nextStep: Double = 0,
                 seed: UInt32 = 0x517C_C1B7, ocean: Double = 0, swell: Double = 0,
                 breeze: Double = 0, drift: Double = 0) {
        self.seconds = seconds
        self.chord = chord
        self.step = step
        self.nextStep = nextStep
        self.seed = seed
        self.ocean = ocean
        self.swell = swell
        self.breeze = breeze
        self.drift = drift
    }
}

/// Immutable control snapshot passed lock-free into the audio render kernel.
public struct KernelControlState: Sendable, Equatable {
    public var mode: SoundscapeMode
    public var effectiveMode: SoundscapeMode
    public var bedsideRoom: BedsideRoom
    public var params: SoundscapeParams
    public var volume: Float
    public var isPlaying: Bool
    public var arcEnvelope: Float
    public var wakeChimeActive: Bool
    /// The built-in speaker can't play the low pads, so the noise beds dominate. This voicing lifts
    /// the pads an octave and turns the beds down.
    public var speakerVoicing: Bool
    /// 0...1: how far the alarm chime has escalated.
    public var alarmLevel: Float
    public var layerMix: SoundscapeLayerMix
    public var biometricPulseScale: Float
    public var isStereoHeadphones: Bool
    public var meditationBellTrigger: UInt32
    public var meditationBellPitch: Float
    /// False while no screen reads `visualSnapshot()`; the render loop then skips the band analyser.
    public var analysisEnabled: Bool
    var heldChord: UInt16?
    var coast: CoastalMix?
    var own: OwnSound?
    var progress: Double?
    var start = MusicPosition()
    var revision: UInt64 = 0

    /// The alarm always plays its own sound.
    fileprivate var playedOwn: OwnSound? { wakeChimeActive ? nil : own }

    fileprivate var usesCoast: Bool { coast != nil && mode.supportsCoast && !wakeChimeActive }

    fileprivate var usesWarmRainVoicing: Bool {
        effectiveMode == .bedside && bedsideRoom.voice == .warmRain && !layerMix.isCustomActive && !wakeChimeActive
    }

    fileprivate var natureDetail: NatureDetail? {
        guard !wakeChimeActive else { return nil }
        if usesWarmRainVoicing && bedsideRoom == .rainOnGlass { return .glass }
        guard let requested = layerMix.detail, requested == NatureDetail(mode: mode) else { return nil }
        return requested
    }

    fileprivate var usesCrystalBowls: Bool {
        effectiveMode == .bedside && bedsideRoom.voice == .crystalBowls && !layerMix.isCustomActive && !wakeChimeActive
    }

    public init(
        mode: SoundscapeMode = .focus,
        effectiveMode: SoundscapeMode? = nil,
        bedsideRoom: BedsideRoom = .warmRain,
        params: SoundscapeParams = SoundscapeMode.focus.defaultParams,
        volume: Float = 0.75,
        isPlaying: Bool = false,
        arcEnvelope: Float = 1.0,
        wakeChimeActive: Bool = false,
        speakerVoicing: Bool = false,
        alarmLevel: Float = 0,
        layerMix: SoundscapeLayerMix = SoundscapeLayerMix(),
        biometricPulseScale: Float = 1.0,
        isStereoHeadphones: Bool = false,
        meditationBellTrigger: UInt32 = 0,
        meditationBellPitch: Float = 432.0,
        analysisEnabled: Bool = true
    ) {
        self.mode = mode
        self.effectiveMode = effectiveMode ?? (mode == .adaptive ? CircadianProfile.current().underlyingMode : mode)
        self.bedsideRoom = bedsideRoom
        self.params = params
        self.volume = min(max(volume, 0), 1)
        self.isPlaying = isPlaying
        self.arcEnvelope = min(max(arcEnvelope, 0), 1)
        self.wakeChimeActive = wakeChimeActive
        self.speakerVoicing = speakerVoicing
        self.alarmLevel = min(max(alarmLevel, 0), 1)
        self.layerMix = layerMix
        self.biometricPulseScale = min(max(biometricPulseScale, 0.8), 1.2)
        self.isStereoHeadphones = isStereoHeadphones
        self.meditationBellTrigger = meditationBellTrigger
        self.meditationBellPitch = meditationBellPitch
        self.analysisEnabled = analysisEnabled
    }
}

/// Pure stereo synthesis kernel: zero heap allocations during `render`, testable offline.
public final class SoundscapeKernel: @unchecked Sendable {
    public let sampleRate: Float
    private let srDouble: Double
    private let oneSecond: Int
    private let gainCoeff: Float
    private let binauralCoeff: Float
    private let amCoeff: Float
    private let thunderDecay: Float
    private let lastResortCoeff: Float
    private let crackleDecay: Float
    private let bowlBusCoeff: Float

    private let pendingControl = OSAllocatedUnfairLock<KernelControlState?>(initialState: nil)
    private let isActiveAtomic = Atomic<Bool>(false)
    private let isBinauralAtomic = Atomic<Bool>(false)
    private let peakLevelBitsAtomic = Atomic<UInt32>(0)
    private let renderedBlocksAtomic = Atomic<UInt64>(0)
    private var control = KernelControlState()
    private var rng = XorShift32(seed: MusicPosition().seed)
    private var details: NatureVoice
    private var detailGain: Float = 0
    private var coast: CoastalScore
    private var coastGain: Float = 0
    private var ownVoice: OwnVoice
    private var ownGain: Float = 0
    /// What fades out after the owner leaves an own sound.
    private var lastOwn = OwnSound()
    private var musicFrame = 0
    private var revision: UInt64 = 0
    private let publishedPosition = OSAllocatedUnfairLock(initialState: (cursor: MusicPosition(), notes: 0, drops: 0))
    var position: MusicPosition { publishedPosition.withLock { $0.cursor } }
    var coastalCounts: (notes: Int, drops: Int) { publishedPosition.withLock { ($0.notes, $0.drops) } }
    private var bowlRng = XorShift32(seed: 0xB0A1_5010)
    private var mainBed: FilteredNoiseBed
    private var textureBed: FilteredNoiseBed
    private var thunderBed: FilteredNoiseBed
    private var pads: InlineArray<4, PadVoice>
    private var pulses: InlineArray<6, PulseVoice>
    private var bowls: InlineArray<4, CrystalBowlVoice>
    private var nextPulseSlot: Int = 0
    private var bowlSamplesUntilStrike: Int = 0
    private var bowlLastPitchIndex: Int = 0
    private var bowlBusGain: Float = 0
    private var spaceFX: StereoSpaceFX
    private let analyser: BandAnalyser

    private var masterGain: Float = 0
    private var binauralGain: Float = 0
    private var lastResortGain: Float = 0
    private var lastResortPhase: Double = 0
    private var lastResortSample: Int = 0
    private var binauralPhaseL: Double = 0
    private var binauralPhaseR: Double = 0
    private var lastBellTrigger: UInt32 = 0
    private var samplesUntilNextStep: Int = 0
    private var stepIndex: Int = 0
    private var chordIndex: Int = 0
    private let publishedChord = Atomic<UInt16>(0)
    var soundingChord: UInt16 { publishedChord.load(ordering: .relaxed) }
    static let trainRhythmHz = 1.25
    private var trainPhase: Double = 0
    private var wood = WoodenKnock()
    private var woodGain: Float = 0
    private var sympathetic: SympatheticBowls
    private var resonanceGain: Float = 0
    private var rainIntensity: Float = 0.5
    private var rainIntensityTarget: Float = 0.5
    private var rainStepsToNextTarget = 0
    private var oceanPhase: Double = 0
    private var oceanDriftPhase: Double = 0
    private var breezePhase: Double = 0
    private var breezeDriftPhase: Double = 0
    private var amPhase: Double = 0
    private var amDepthCurrent: Float = 0
    private var thunderEnvelope: Float = 0
    private var crackleEnvelope: Float = 0

    private typealias Chord = InlineArray<4, Double>

    private static let focusChords: InlineArray<4, Chord> = [
        [110.0, 164.81, 220.0, 293.66],
        [98.0, 146.83, 220.0, 293.66],
        [130.81, 196.0, 246.94, 329.63],
        [87.31, 130.81, 196.0, 261.63]
    ]

    private static let studyChords: InlineArray<4, Chord> = [
        [130.81, 196.0, 246.94, 293.66],
        [110.0, 164.81, 220.0, 261.63],
        [98.0, 146.83, 196.0, 246.94],
        [87.31, 130.81, 174.61, 220.0]
    ]

    private static let energizeChords: InlineArray<4, Chord> = [
        [130.81, 196.0, 261.63, 329.63],
        [146.83, 220.0, 293.66, 392.0],
        [164.81, 246.94, 329.63, 392.0],
        [110.0, 164.81, 246.94, 329.63]
    ]

    private static let transitChords: InlineArray<2, Chord> = [
        [98.0, 146.83, 196.0, 293.66],
        [87.31, 130.81, 196.0, 261.63]
    ]

    private static let relaxChords: InlineArray<4, Chord> = [
        [98.0, 146.83, 196.0, 246.94],
        [87.31, 130.81, 174.61, 220.0],
        [82.41, 123.47, 164.81, 246.94],
        [73.42, 110.0, 164.81, 220.0]
    ]

    private static let meditateChords: InlineArray<2, Chord> = [
        [108.0, 162.0, 216.0, 324.0],
        [96.0, 144.0, 216.0, 288.0]
    ]

    private static let sleepChords: InlineArray<2, Chord> = [
        [65.41, 98.0, 130.81, 196.0],
        [55.0, 82.41, 110.0, 164.81]
    ]

    private static let oceanChords: InlineArray<2, Chord> = [
        [82.41, 123.47, 164.81, 246.94],
        [73.42, 110.0, 146.83, 220.0]
    ]

    private static let forestChords: InlineArray<2, Chord> = [
        [98.0, 146.83, 220.0, 293.66],
        [110.0, 164.81, 246.94, 329.63]
    ]

    private static let fireplaceChords: InlineArray<2, Chord> = [
        [73.42, 110.0, 146.83, 220.0],
        [65.41, 98.0, 146.83, 196.0]
    ]

    private static let binauralChords: InlineArray<2, Chord> = [
        [110.0, 165.0, 220.0, 330.0],
        [98.0, 147.0, 196.0, 294.0]
    ]

    private static let pulseScaleHz: InlineArray<7, Double> = [
        220.0, 261.63, 293.66, 329.63, 392.0, 440.0, 523.25
    ]

    private static let dropletScaleHz: InlineArray<5, Double> = [
        587.33, 659.25, 783.99, 880.0, 1046.5
    ]

    /// Original open pentatonic pitches (A3, B3, D4, E4, G4): warm on headphones and above phone-speaker roll-off.
    static let crystalBowlPitchesHz: InlineArray<5, Double> = [
        220.0, 246.94, 293.66, 329.63, 392.0
    ]

    public init(sampleRate: Float = 44100) {
        let sr = max(sampleRate, 8000)
        self.sampleRate = sr
        self.srDouble = Double(sr)
        self.details = NatureVoice(rate: sr)
        self.coast = CoastalScore(rate: sr)
        self.ownVoice = OwnVoice(rate: sr)
        self.sympathetic = SympatheticBowls(rate: Double(sr))
        self.oneSecond = max(1, Int(sr))
        self.gainCoeff = 1.0 - exp(-1.0 / (0.045 * sr))
        self.binauralCoeff = 1.0 - exp(-1.0 / (0.080 * sr))
        self.amCoeff = 1.0 - exp(-1.0 / (0.080 * sr))
        self.thunderDecay = exp(-1.0 / (2.4 * sr))
        // 5 ms edges: fast enough for a crisp on/off pattern, slow enough not to click.
        self.lastResortCoeff = 1.0 - exp(-1.0 / (0.005 * sr))
        self.crackleDecay = exp(-1.0 / (0.018 * sr))
        self.bowlBusCoeff = 1.0 - exp(-1.0 / (0.20 * sr))
        self.mainBed = FilteredNoiseBed(seed: 0xA1B2_C3D4, sampleRate: sr, color: .pink)
        self.textureBed = FilteredNoiseBed(seed: 0x1357_2468, sampleRate: self.sampleRate, color: .pink)
        self.thunderBed = FilteredNoiseBed(seed: 0x9988_7766, sampleRate: self.sampleRate, color: .brown)
        self.thunderBed.configure(lowpassHz: 110, highpassHz: 22, color: .brown, sampleRate: self.sampleRate)
        self.pads = [
            PadVoice(frequency: 110.0, pan: 0.28, lfoRate: 0.055, phaseOffset: 0.0),
            PadVoice(frequency: 164.81, pan: 0.72, lfoRate: 0.071, phaseOffset: 0.25),
            PadVoice(frequency: 220.0, pan: 0.40, lfoRate: 0.043, phaseOffset: 0.50),
            PadVoice(frequency: 293.66, pan: 0.60, lfoRate: 0.063, phaseOffset: 0.75)
        ]
        self.pulses = InlineArray<6, PulseVoice>(repeating: PulseVoice())
        self.bowls = InlineArray<4, CrystalBowlVoice>(repeating: CrystalBowlVoice())
        self.bowlSamplesUntilStrike = max(64, Int(0.35 * sr))
        self.spaceFX = StereoSpaceFX(sampleRate: self.sampleRate)
        self.analyser = BandAnalyser(sampleRate: self.sampleRate)
        applyModeTargets()
    }

    public func updateControl(_ newState: KernelControlState) {
        pendingControl.withLock { $0 = newState }
    }

    public func visualSnapshot() -> AudioVisualSnapshot {
        analyser.read()
    }

    /// True while the audio kernel is actively outputting non-silent audio.
    public var isAudioActive: Bool {
        isActiveAtomic.load(ordering: .relaxed)
    }

    /// True while stereo binaural carriers are actively rendering on the audio thread.
    public var isBinauralRendering: Bool {
        isBinauralAtomic.load(ordering: .relaxed)
    }

    /// Peak absolute output sample (`0...1`) from the most recently rendered audio block.
    public var lastBlockPeak: Float {
        Float(bitPattern: peakLevelBitsAtomic.load(ordering: .relaxed))
    }

    private func applyModeTargets() {
        let brightness = Float(control.params.brightness)
        let warmth = Float(control.params.warmth)
        let activeMode = control.effectiveMode
        let spectrum = control.layerMix.noiseSpectrum

        switch activeMode {
        case .adaptive, .focus:
            mainBed.configure(lowpassHz: 380 + brightness * 720, highpassHz: 48, color: .pink, sampleRate: sampleRate)
            textureBed.configure(lowpassHz: 1500 + brightness * 1100, highpassHz: 520, color: .pink, sampleRate: sampleRate)
        case .binaural:
            mainBed.configure(lowpassHz: 300 + brightness * 500, highpassHz: 40, color: .pink, sampleRate: sampleRate)
            textureBed.configure(lowpassHz: 1200 + brightness * 800, highpassHz: 320, color: .pink, sampleRate: sampleRate)
        case .study:
            mainBed.configure(lowpassHz: 310 + brightness * 420, highpassHz: 42, color: .pink, sampleRate: sampleRate)
            textureBed.configure(lowpassHz: 1150, highpassHz: 380, color: .pink, sampleRate: sampleRate)
        case .energize:
            mainBed.configure(lowpassHz: 620 + brightness * 1100, highpassHz: 60, color: .pink, sampleRate: sampleRate)
            textureBed.configure(lowpassHz: 2600 + brightness * 1800, highpassHz: 650, color: .white, sampleRate: sampleRate)
        case .transit:
            configureNoiseBed(for: spectrum, brightness: brightness, baseLowpass: 260, baseHighpass: 32)
            textureBed.configure(lowpassHz: 950, highpassHz: 280, color: .pink, sampleRate: sampleRate)
        case .cafe:
            mainBed.configure(lowpassHz: 620 + brightness * 520, highpassHz: 110, color: .pink, sampleRate: sampleRate)
            textureBed.configure(lowpassHz: 1850 + brightness * 700, highpassHz: 420, color: .pink, sampleRate: sampleRate)
        case .brownNoise:
            configureNoiseBed(for: spectrum, brightness: brightness, baseLowpass: 220, baseHighpass: 24)
            textureBed.configure(lowpassHz: 420, highpassHz: 80, color: spectrum == .brown ? .brown : .pink, sampleRate: sampleRate)
        case .relax:
            mainBed.configure(lowpassHz: 320 + brightness * 650, highpassHz: 35, color: .pink, sampleRate: sampleRate)
            textureBed.configure(lowpassHz: 1100 + brightness * 900, highpassHz: 300, color: .pink, sampleRate: sampleRate)
        case .meditate:
            mainBed.configure(lowpassHz: 260 + brightness * 420, highpassHz: 32, color: .pink, sampleRate: sampleRate)
            textureBed.configure(lowpassHz: 850, highpassHz: 220, color: .pink, sampleRate: sampleRate)
        case .nightSky:
            mainBed.configure(lowpassHz: 300 + brightness * 420, highpassHz: 35, color: .pink, sampleRate: sampleRate)
            textureBed.configure(lowpassHz: 1400 + brightness * 600, highpassHz: 360, color: .pink, sampleRate: sampleRate)
        case .rain:
            mainBed.configure(lowpassHz: 720 + brightness * 750, highpassHz: 75, color: .pink, sampleRate: sampleRate)
            textureBed.configure(lowpassHz: 2200 + brightness * 1000, highpassHz: 900, color: .white, sampleRate: sampleRate)
        case .ocean:
            mainBed.configure(lowpassHz: 480 + brightness * 680, highpassHz: 36, color: .pink, sampleRate: sampleRate)
            textureBed.configure(lowpassHz: 1700 + brightness * 1100, highpassHz: 420, color: .pink, sampleRate: sampleRate)
        case .forest:
            mainBed.configure(lowpassHz: 520 + brightness * 720, highpassHz: 65, color: .pink, sampleRate: sampleRate)
            textureBed.configure(lowpassHz: 2400 + brightness * 1400, highpassHz: 700, color: .pink, sampleRate: sampleRate)
        case .fireplace:
            mainBed.configure(lowpassHz: 230 + brightness * 240, highpassHz: 30, color: .brown, sampleRate: sampleRate)
            textureBed.configure(lowpassHz: 3600 + brightness * 1800, highpassHz: 1400, color: .white, sampleRate: sampleRate)
        case .sleep:
            mainBed.configure(lowpassHz: 180 + (1.0 - warmth) * 140, highpassHz: 25, color: .pink, sampleRate: sampleRate)
            textureBed.configure(lowpassHz: 360, highpassHz: 90, color: .pink, sampleRate: sampleRate)
        case .bedside:
            switch control.bedsideRoom.voice {
            case .warmRain:
                if control.usesWarmRainVoicing {
                    mainBed.configure(lowpassHz: 400 + brightness * 300, highpassHz: 50, color: .pink, sampleRate: sampleRate)
                    textureBed.configure(lowpassHz: 2100, highpassHz: 600, color: .pink, sampleRate: sampleRate)
                } else {
                    mainBed.configure(lowpassHz: 580 + brightness * 550, highpassHz: 50, color: .pink, sampleRate: sampleRate)
                    textureBed.configure(lowpassHz: 2400, highpassHz: 750, color: .pink, sampleRate: sampleRate)
                }
            case .nightTrain:
                mainBed.configure(lowpassHz: 185, highpassHz: 28, color: .brown, sampleRate: sampleRate)
                textureBed.configure(lowpassHz: 480, highpassHz: 110, color: .pink, sampleRate: sampleRate)
            case .duskRoom:
                mainBed.configure(lowpassHz: 270, highpassHz: 32, color: .pink, sampleRate: sampleRate)
                textureBed.configure(lowpassHz: 900, highpassHz: 240, color: .pink, sampleRate: sampleRate)
            case .crystalBowls:
                mainBed.configure(lowpassHz: 220 + brightness * 140, highpassHz: 32, color: .pink, sampleRate: sampleRate)
                textureBed.configure(lowpassHz: 700, highpassHz: 180, color: .pink, sampleRate: sampleRate)
            }
        }
    }

    private func configureNoiseBed(for spectrum: NoiseSpectrum, brightness: Float, baseLowpass: Float, baseHighpass: Float) {
        switch spectrum {
        case .brown:
            mainBed.configure(lowpassHz: baseLowpass + brightness * 240, highpassHz: baseHighpass, color: .brown, sampleRate: sampleRate)
        case .pink:
            mainBed.configure(lowpassHz: 950 + brightness * 900, highpassHz: 32, color: .pink, sampleRate: sampleRate)
        case .speechMask:
            // Warm mid-band shaped pink noise targeting 220 Hz - 2.2 kHz vocal formants.
            mainBed.configure(lowpassHz: 1950 + brightness * 650, highpassHz: 180, color: .pink, sampleRate: sampleRate)
        }
    }

    private func currentChord() -> Chord {
        switch control.effectiveMode {
        case .adaptive, .focus: Self.focusChords[chordIndex % Self.focusChords.count]
        case .binaural: Self.binauralChords[chordIndex % Self.binauralChords.count]
        case .study: Self.studyChords[chordIndex % Self.studyChords.count]
        case .energize: Self.energizeChords[chordIndex % Self.energizeChords.count]
        case .transit: Self.transitChords[chordIndex % Self.transitChords.count]
        case .cafe: Self.studyChords[chordIndex % Self.studyChords.count]
        case .brownNoise: Self.sleepChords[chordIndex % Self.sleepChords.count]
        case .relax, .rain: Self.relaxChords[chordIndex % Self.relaxChords.count]
        case .ocean: Self.oceanChords[chordIndex % Self.oceanChords.count]
        case .forest: Self.forestChords[chordIndex % Self.forestChords.count]
        case .fireplace: Self.fireplaceChords[chordIndex % Self.fireplaceChords.count]
        case .meditate, .nightSky: Self.meditateChords[chordIndex % Self.meditateChords.count]
        case .sleep, .bedside: Self.sleepChords[chordIndex % Self.sleepChords.count]
        }
    }

    private func stepDurationSamples() -> Int {
        if control.wakeChimeActive {
            // Escalates from gentle 0.55s chime cadence to urgent 0.26s repeating cadence.
            let stepSeconds = 0.55 - 0.29 * Double(control.alarmLevel)
            return max(64, Int(stepSeconds * Double(sampleRate)))
        }
        let tempoBPM: Double
        switch control.effectiveMode {
        case .adaptive, .focus: tempoBPM = 96.0
        case .binaural: tempoBPM = 84.0
        case .study: tempoBPM = 78.0
        case .energize: tempoBPM = 114.0
        case .transit: tempoBPM = 72.0
        case .cafe: tempoBPM = 76.0
        case .brownNoise: tempoBPM = 44.0
        case .relax: tempoBPM = 64.0
        case .meditate: tempoBPM = 48.0
        case .nightSky: tempoBPM = 50.0
        case .rain: tempoBPM = 60.0
        case .ocean: tempoBPM = 46.0
        case .forest: tempoBPM = 58.0
        case .fireplace: tempoBPM = 88.0
        case .sleep: tempoBPM = 44.0
        case .bedside: tempoBPM = control.bedsideRoom.voice == .nightTrain ? 76.0 : 52.0
        }
        let sixteenthSeconds = 60.0 / (tempoBPM * Double(control.biometricPulseScale)) / 4.0
        return max(64, Int(sixteenthSeconds * Double(sampleRate)))
    }

    private static let chimeNotes: InlineArray<4, Double> = [392.0, 493.88, 587.33, 783.99]

    private func updatePads() {
        let activeMode = control.effectiveMode
        let chord = currentChord()
        // The chord tables have two or four entries. Their indices repeat before this counter wraps.
        publishedChord.store(UInt16(truncatingIfNeeded: chordIndex), ordering: .relaxed)
        let density = Float(control.params.density)
        let warmth = Float(control.params.warmth)
        let rainPadScale: Float = if control.usesCrystalBowls {
            0.16
        } else if activeMode == .rain || activeMode == .ocean || activeMode == .fireplace {
            0.38
        } else if activeMode == .brownNoise {
            0.16
        } else {
            1.0
        }
        let customHarmonicScale: Float = control.layerMix.isCustomActive ? Float(control.layerMix.harmonics) : 1.0
        let padGainBase: Float = (0.045 + density * 0.065) * (0.7 + warmth * 0.3) * rainPadScale * customHarmonicScale
        let stereoSpread: Double = if control.layerMix.isCustomActive && control.layerMix.binauralHz > 0.2 {
            control.layerMix.binauralHz
        } else {
            switch activeMode {
            case .meditate: 4.5
            case .binaural: 8.0 + Double(control.params.pulse) * 4.0 // 8...12 Hz alpha entrainment
            case .focus: 1.2
            default: 0.25
            }
        }
        let speaker = control.speakerVoicing
        let padOctave: Double = speaker ? 2.0 : 1.0
        let padLift: Float = speaker ? 1.3 : 1.0

        for i in 0..<pads.count {
            let freq = chord[i % chord.count]
            let voiceWeight: Float = i == 0 ? 1.15 : (i == 3 ? 0.65 : 0.85)
            pads[i].setTarget(frequency: freq * padOctave, gain: padGainBase * voiceWeight * padLift, stereoSpreadHz: stereoSpread)
        }
    }

    private func advanceStep() {
        stepIndex &+= 1
        if let held = control.heldChord, control.mode.supportsHold, !control.wakeChimeActive {
            chordIndex = Int(held)
        } else if stepIndex % 32 == 0 {
            // Gentle non-repeating progression: usually steps forward, occasionally holds or skips for anti-habituation.
            let roll = rng.nextUnit()
            if roll < 0.72 {
                chordIndex &+= 1
            } else if roll < 0.88 {
                chordIndex &+= 2
            }
        }

        if control.wakeChimeActive {
            let freq = Self.chimeNotes[stepIndex % Self.chimeNotes.count]
            // The chime steps back while the last-resort tone plays, so the two do not mask each other.
            let baseLevel: Float = (0.22 + 0.36 * control.alarmLevel)
                * (control.alarmLevel >= Self.lastResortLevel ? 0.45 : 1)
            pulses[nextPulseSlot].trigger(
                frequency: freq,
                level: baseLevel,
                pan: 0.5,
                decaySeconds: 1.5 - 0.45 * control.alarmLevel,
                sampleRate: sampleRate
            )
            nextPulseSlot = (nextPulseSlot + 1) % pulses.count

            // Stage 2+: add octave shimmer so the chime cuts through sleep.
            if control.alarmLevel >= 0.35 && stepIndex % 2 == 0 {
                pulses[nextPulseSlot].trigger(
                    frequency: freq * 2.0,
                    level: baseLevel * 0.55 * min(1, (control.alarmLevel - 0.35) / 0.4),
                    pan: 0.35,
                    decaySeconds: 1.0,
                    sampleRate: sampleRate
                )
                nextPulseSlot = (nextPulseSlot + 1) % pulses.count
            }

            // Stage 3+: add bright fifth accent for urgent repeating wake-up.
            if control.alarmLevel >= 0.65 && stepIndex % 3 == 0 {
                pulses[nextPulseSlot].trigger(
                    frequency: freq * 1.5,
                    level: baseLevel * 0.5 * min(1, (control.alarmLevel - 0.65) / 0.35),
                    pan: 0.65,
                    decaySeconds: 0.85,
                    sampleRate: sampleRate
                )
                nextPulseSlot = (nextPulseSlot + 1) % pulses.count
            }

            mainBed.setTargetGain(0.03)
            textureBed.setTargetGain(0.01)
            return
        }

        updatePads()
        let activeMode = control.effectiveMode
        let speaker = control.speakerVoicing
        let usesWarmRainVoicing = control.usesWarmRainVoicing
        let bedScale: Float = speaker ? 0.35 : 1.0
        let textureScale: Float = if !speaker { 1.0 } else if usesWarmRainVoicing { 0.34 } else { 0.15 }

        if usesWarmRainVoicing {
            // Vary the rain on a slower timescale than the drop clock. Both the running intensity
            // and the bed's gain ramp smooth each new target rather than stepping the volume.
            if rainStepsToNextTarget == 0 {
                rainIntensityTarget = rng.nextUnit()
                rainStepsToNextTarget = 24 + Int(rng.nextUInt32() % 32)
            }
            rainStepsToNextTarget -= 1
            rainIntensity += (rainIntensityTarget - rainIntensity) * 0.10
        }

        let bedBase: Float
        let textureLevel: Float
        if control.layerMix.isCustomActive {
            let mix = control.layerMix
            bedBase = Float(mix.rain * 0.20 + mix.ocean * 0.18 + mix.fire * 0.12 + mix.wind * 0.11 + mix.brownNoise * 0.24 + 0.025)
            textureLevel = Float(mix.rain * 0.06 + mix.wind * 0.05 + mix.ocean * 0.04 + 0.01)
            if mix.fire > 0.08 && rng.nextUnit() < Float(mix.fire) * 0.32 {
                crackleEnvelope = 0.4 + rng.nextUnit() * 0.55
            }
            if mix.thunder > 0.08 {
                thunderBed.setTargetGain(Float(mix.thunder) * 0.38 * bedScale)
                if stepIndex % 40 == 0 && rng.nextUnit() < Float(mix.thunder) * 0.45 {
                    thunderEnvelope = 0.65 + rng.nextUnit() * 0.35
                }
            } else {
                thunderBed.setTargetGain(0.0)
            }
            if mix.chimes > 0.06 && stepIndex % 12 == 0 && rng.nextUnit() < Float(mix.chimes) * 0.55 {
                let noteIndex = Int(rng.nextUInt32() % 4)
                let freq = Self.meditateChords[chordIndex % Self.meditateChords.count][noteIndex] * 2.0
                pulses[nextPulseSlot].trigger(
                    frequency: freq,
                    level: Float(mix.chimes) * 0.05,
                    pan: 0.2 + rng.nextUnit() * 0.6,
                    decaySeconds: 2.6,
                    sampleRate: sampleRate
                )
                nextPulseSlot = (nextPulseSlot + 1) % pulses.count
            }
            if mix.droplets > 0.06 && rng.nextUnit() < Float(mix.droplets) * 0.32 {
                let noteIndex = Int(rng.nextUInt32() % UInt32(Self.dropletScaleHz.count))
                pulses[nextPulseSlot].trigger(
                    frequency: Self.dropletScaleHz[noteIndex],
                    level: Float(mix.droplets) * 0.022,
                    pan: 0.12 + rng.nextUnit() * 0.76,
                    decaySeconds: 0.18,
                    sampleRate: sampleRate
                )
                nextPulseSlot = (nextPulseSlot + 1) % pulses.count
            }
        } else {
            bedBase = switch activeMode {
            case .rain: 0.22
            case .ocean: 0.20
            case .forest: 0.11
            case .fireplace: 0.14
            case .transit: 0.12
            case .cafe: 0.13
            case .brownNoise: 0.26
            case .binaural: 0.04
            case .bedside:
                switch control.bedsideRoom.voice {
                case .warmRain: 0.12
                case .nightTrain: 0.10
                case .duskRoom: 0.045
                case .crystalBowls: 0.016
                }
            case .sleep: 0.055
            case .study: 0.045
            default: 0.06
            }
            textureLevel = switch activeMode {
            case .rain: 0.065
            case .ocean: 0.055
            case .forest: 0.048
            case .fireplace: 0.015
            case .cafe: 0.032
            case .brownNoise: 0.004
            case .bedside where usesWarmRainVoicing: 0.045 + rainIntensity * 0.075
            case .bedside where control.usesCrystalBowls: 0.003
            case .sleep: 0.006
            case .study: 0.008 + Float(control.params.brightness) * 0.012
            default: 0.012 + Float(control.params.brightness) * 0.018
            }
        }
        mainBed.setTargetGain(bedBase * bedScale * (1.0 - Float(control.params.pulse) * 0.165))
        textureBed.setTargetGain(textureLevel * textureScale)

        if !control.layerMix.isCustomActive {
            if activeMode == .rain {
                thunderBed.setTargetGain(0.35 * bedScale)
                if stepIndex % 48 == 0 && rng.nextUnit() < 0.35 {
                    thunderEnvelope = 1.0
                }
            } else {
                thunderBed.setTargetGain(0.0)
            }
        }

        let pulseAmount = Float(control.params.pulse)
        switch activeMode {
        case .adaptive, .focus, .binaural, .study, .energize, .transit, .relax, .cafe:
            if pulseAmount > 0.03 && !control.usesCoast {
                let triggerChance: Float = switch activeMode {
                case .energize: (stepIndex % 2 == 0 ? 0.55 : 0.24) * (0.45 + pulseAmount * 0.55)
                case .adaptive, .focus: (stepIndex % 2 == 0 ? 0.36 : 0.10) * (0.4 + pulseAmount * 0.6)
                case .binaural: (stepIndex % 2 == 0 ? 0.42 : 0.16) * (0.4 + pulseAmount * 0.6)
                case .study: (stepIndex % 8 == 0 ? 0.24 : 0.04) * (0.35 + pulseAmount * 0.65)
                case .transit: (stepIndex % 4 == 0 ? 0.28 : 0.06) * pulseAmount
                default: (stepIndex % 4 == 0 ? 0.30 : 0.06) * pulseAmount
                }
                if rng.nextUnit() < triggerChance {
                    let noteIndex = Int(rng.nextUInt32() % UInt32(Self.pulseScaleHz.count))
                    let freq = Self.pulseScaleHz[noteIndex]
                    let pan = 0.25 + rng.nextUnit() * 0.50
                    let decay: Float = switch activeMode {
                    case .energize: 0.42
                    case .focus: 0.48
                    case .study: 1.35
                    default: 1.15
                    }
                    let pulseLevel: Float = switch activeMode {
                    case .focus: 0.044 * pulseAmount
                    case .study: 0.030 * pulseAmount
                    default: 0.055 * pulseAmount
                    }
                    pulses[nextPulseSlot].trigger(
                        frequency: freq,
                        level: pulseLevel,
                        pan: pan,
                        decaySeconds: decay,
                        sampleRate: sampleRate
                    )
                    nextPulseSlot = (nextPulseSlot + 1) % pulses.count
                }
            }
        case .forest:
            if stepIndex % 8 == 0 && rng.nextUnit() < 0.22 {
                let noteIndex = Int(rng.nextUInt32() % UInt32(Self.pulseScaleHz.count))
                pulses[nextPulseSlot].trigger(
                    frequency: Self.pulseScaleHz[noteIndex] * 1.5,
                    level: 0.022,
                    pan: 0.15 + rng.nextUnit() * 0.70,
                    decaySeconds: 1.8,
                    sampleRate: sampleRate
                )
                nextPulseSlot = (nextPulseSlot + 1) % pulses.count
            }
        case .fireplace:
            if rng.nextUnit() < 0.28 {
                crackleEnvelope = 0.45 + rng.nextUnit() * 0.55
            }
        case .meditate, .nightSky:
            if stepIndex % 16 == 0 && rng.nextUnit() < (activeMode == .nightSky ? 0.45 : 0.35) {
                let noteIndex = Int(rng.nextUInt32() % 4)
                let mult = activeMode == .nightSky ? 3.0 : 2.0
                let freq = Self.meditateChords[chordIndex % Self.meditateChords.count][noteIndex] * mult
                pulses[nextPulseSlot].trigger(
                    frequency: freq,
                    level: activeMode == .nightSky ? 0.028 : 0.035,
                    pan: 0.25 + rng.nextUnit() * 0.50,
                    decaySeconds: 2.8,
                    sampleRate: sampleRate
                )
                nextPulseSlot = (nextPulseSlot + 1) % pulses.count
            }
        case .rain:
            if rng.nextUnit() < 0.24 {
                let noteIndex = Int(rng.nextUInt32() % UInt32(Self.dropletScaleHz.count))
                pulses[nextPulseSlot].trigger(
                    frequency: Self.dropletScaleHz[noteIndex],
                    level: 0.015,
                    pan: 0.12 + rng.nextUnit() * 0.76,
                    decaySeconds: 0.16,
                    sampleRate: sampleRate
                )
                nextPulseSlot = (nextPulseSlot + 1) % pulses.count
            }
        case .bedside where control.bedsideRoom.voice == .warmRain:
            let dropChance: Float = usesWarmRainVoicing ? 0.12 + rainIntensity * 0.23 : 0.14
            if rng.nextUnit() < dropChance {
                let noteIndex = Int(rng.nextUInt32() % UInt32(Self.dropletScaleHz.count))
                let pan = 0.15 + rng.nextUnit() * 0.70
                let level: Float = usesWarmRainVoicing ? 0.007 + rng.nextUnit() * 0.005 : 0.012
                let decay: Float = usesWarmRainVoicing ? 0.11 + rng.nextUnit() * 0.13 : 0.18
                // Keep the same random sequence for the wash. Glass replaces only the pitched drops.
                if control.natureDetail == .glass { break }
                pulses[nextPulseSlot].trigger(
                    frequency: Self.dropletScaleHz[noteIndex],
                    level: level,
                    pan: pan,
                    decaySeconds: decay,
                    sampleRate: sampleRate
                )
                nextPulseSlot = (nextPulseSlot + 1) % pulses.count
            }
        default:
            break
        }
    }

    /// Renders `frameCount` stereo frames into `left` and `right` buffers.
    public func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }

        if let nextControl = pendingControl.withLockIfAvailable({ pending -> KernelControlState? in
            let value = pending
            pending = nil
            return value
        }) ?? nil {
            let wasCrystalBowls = control.usesCrystalBowls
            let modeChanged = nextControl.effectiveMode != control.effectiveMode
                || nextControl.bedsideRoom != control.bedsideRoom
                || nextControl.wakeChimeActive != control.wakeChimeActive
                || nextControl.layerMix.noiseSpectrum != control.layerMix.noiseSpectrum
                || nextControl.usesWarmRainVoicing != control.usesWarmRainVoicing
                || nextControl.usesCrystalBowls != wasCrystalBowls
                || nextControl.params.brightness != control.params.brightness
                || nextControl.params.warmth != control.params.warmth
            let enteringCoast = !control.usesCoast && nextControl.usesCoast
            let enteringOwn = control.playedOwn == nil && nextControl.playedOwn != nil
            control = nextControl
            details.configure(control.natureDetail)
            if enteringCoast { coast.seek(frame: musicFrame) }
            if enteringOwn { ownVoice.seek(frame: musicFrame) }
            if let own = control.playedOwn { lastOwn = own }
            // Nothing sounds yet, so there is nothing to fade from.
            if masterGain < 0.0001 { ownGain = control.playedOwn == nil ? 0 : 1 }
            if !wasCrystalBowls && control.usesCrystalBowls {
                bowlSamplesUntilStrike = max(64, Int(0.35 * sampleRate))
            }
            if modeChanged {
                applyModeTargets()
            }
            if control.meditationBellTrigger != lastBellTrigger {
                lastBellTrigger = control.meditationBellTrigger
                let pitch = Double(min(max(control.meditationBellPitch, 180), 880))
                pulses[nextPulseSlot].trigger(
                    frequency: pitch,
                    level: 0.085,
                    pan: 0.5,
                    decaySeconds: 3.4,
                    sampleRate: sampleRate
                )
                nextPulseSlot = (nextPulseSlot + 1) % pulses.count
            }
        }

        if control.isPlaying && revision != control.revision {
            revision = control.revision
            let cursor = control.start
            musicFrame = Int((cursor.seconds * srDouble).rounded())
            coast.seek(frame: musicFrame)
            ownVoice.seek(frame: musicFrame)
            stepIndex = cursor.step
            chordIndex = Int(cursor.chord)
            rng = XorShift32(seed: cursor.seed)
            oceanPhase = cursor.ocean
            oceanDriftPhase = cursor.swell
            breezePhase = cursor.breeze
            breezeDriftPhase = cursor.drift
            // Set the pad targets immediately, then keep the remaining fraction of the step.
            if cursor.nextStep > 0 { updatePads() }
            samplesUntilNextStep = Int((cursor.nextStep * srDouble).rounded())
        }
        let coastalMix = control.usesCoast ? control.coast : nil
        let targetCoast: Float = coastalMix == nil ? 0 : 1
        let usesOwn = control.playedOwn != nil
        let alarmMaster = max(control.volume, 0.50 + 0.50 * control.alarmLevel)
        let targetMaster = control.wakeChimeActive
            ? alarmMaster
            : (control.isPlaying ? (control.volume * control.arcEnvelope) : 0.0)
        let binauralActive = control.isPlaying && !control.wakeChimeActive && !usesOwn && control.layerMix.binauralEnabled && control.isStereoHeadphones
        let targetBinauralGain: Float = binauralActive ? Float(control.layerMix.binauralLevel) * 0.14 : 0.0
        let carrierHz = min(max(control.layerMix.binauralCarrierHz, 90), 360)
        let beatHz = min(max(control.layerMix.binauralBeatHz, 1), 24)
        let freqL = carrierHz - beatHz * 0.5
        let freqR = carrierHz + beatHz * 0.5
        let amActive = control.isPlaying && !control.wakeChimeActive && control.layerMix.amEnabled
        let targetAMDepth: Float = amActive ? Float(min(max(control.layerMix.amDepth, 0), 0.22)) : 0.0
        let amRateHz = min(max(control.layerMix.amRateHz, 4), 45)
        let brightness = Float(control.params.brightness)
        let warmth = Float(control.params.warmth)
        let motion = Float(control.params.motion)
        let space = Float(control.params.space)
        let usesWarmRainVoicing = control.usesWarmRainVoicing
        let usesCrystalBowls = control.usesCrystalBowls
        let targetBowlBus: Float = usesCrystalBowls ? 1.0 : 0.0
        let speakerVoicing = control.speakerVoicing
        let isNightTrain = control.effectiveMode == .bedside && control.bedsideRoom.voice == .nightTrain
        let richTrain = isNightTrain && control.bedsideRoom == .woodenTrain &&
            !control.layerMix.isCustomActive && !control.wakeChimeActive
        let richBowls = usesCrystalBowls && control.bedsideRoom == .resonantBowls
        let trainStep = Self.trainRhythmHz / srDouble
        let targetDetail: Float = control.natureDetail == nil ? 0 : (speakerVoicing ? 0.55 : 1)
        let isOcean = control.effectiveMode == .ocean || (control.layerMix.isCustomActive && control.layerMix.ocean > 0.1)
        let isForest = control.effectiveMode == .forest || (control.layerMix.isCustomActive && control.layerMix.wind > 0.1)
        let isFireplace = control.effectiveMode == .fireplace || (control.layerMix.isCustomActive && control.layerMix.fire > 0.1)
        let lastResortActive = control.wakeChimeActive && control.alarmLevel >= Self.lastResortLevel
        let lastResortLevel: Float = lastResortActive ? 0.38 * min(1, (control.alarmLevel - Self.lastResortLevel) / 0.15) : 0

        var blockPeak: Float = 0

        for frame in 0..<frameCount {
            var sumL: Float = 0, sumR: Float = 0
            var bells: (Float, Float) = (0, 0)
            // An own sound replaces the sound of the mode. The mode stands still behind it and costs nothing.
            // The bells of the breathing guide ring over both.
            let ownOnly = ownGain >= 1
            if !ownOnly {
                if samplesUntilNextStep <= 0 {
                    advanceStep()
                    samplesUntilNextStep = stepDurationSamples()
                }
                samplesUntilNextStep -= 1

                var bedGainMod: Float = 1.0
                if isNightTrain {
                    if richTrain && trainPhase < trainStep { wood.strike(rate: sampleRate) }
                    trainPhase += trainStep
                    if trainPhase >= 1.0 { trainPhase -= 1.0 }
                    // The bump is zero in the second half of the turn, so the doubled phase stays below 1.
                    let bump = trainPhase < 0.5 ? sine(turns: trainPhase) * max(0, sine(turns: trainPhase * 2)) : 0
                    bedGainMod = 0.82 + 0.36 * bump
                } else if isOcean {
                    // Dual incommensurate LFOs (golden-ratio offset) produce natural non-metronomic surf swells.
                    oceanPhase += 0.115 / srDouble
                    if oceanPhase >= 1.0 { oceanPhase -= 1.0 }
                    oceanDriftPhase += 0.0439 / srDouble
                    if oceanDriftPhase >= 1.0 { oceanDriftPhase -= 1.0 }
                    let wave = 0.5 + 0.5 * sine(turns: oceanPhase)
                    let swell = 0.72 + 0.28 * sine(turns: oceanDriftPhase)
                    bedGainMod = 0.40 + 0.88 * wave * wave * swell
                } else if isForest {
                    breezePhase += 0.085 / srDouble
                    if breezePhase >= 1.0 { breezePhase -= 1.0 }
                    breezeDriftPhase += 0.0325 / srDouble
                    if breezeDriftPhase >= 1.0 { breezeDriftPhase -= 1.0 }
                    let gust = 0.5 + 0.5 * sine(turns: breezePhase)
                    let canopy = 0.75 + 0.25 * sine(turns: breezeDriftPhase)
                    bedGainMod = 0.62 + 0.56 * gust * canopy
                }

                let thunder: Float
                if thunderEnvelope > 1e-5 {
                    thunder = thunderBed.nextSample() * thunderEnvelope
                    thunderEnvelope *= thunderDecay
                } else {
                    thunder = 0
                    thunderEnvelope = 0
                }

                let rawTexture = textureBed.nextSample()
                let crackleSample: Float
                if isFireplace {
                    crackleSample = rawTexture * (0.35 + crackleEnvelope * 3.8)
                    crackleEnvelope *= crackleDecay
                } else {
                    crackleSample = 0
                }

                let bedL = mainBed.nextSample() * bedGainMod + thunder * 0.9 + crackleSample * 0.7
                let texture = rawTexture * 0.55
                let bedR = bedL * 0.92 + texture + thunder * 0.85 + crackleSample * 0.9

                // Speaker- & headphone-safe gentle amplitude modulation (10 Hz alpha / 14 Hz focus / 40 Hz gamma).
                amDepthCurrent += amCoeff * (targetAMDepth - amDepthCurrent)
                let amMod: Float
                if amDepthCurrent > 0.0002 {
                    amPhase += amRateHz / srDouble
                    if amPhase >= 1.0 { amPhase -= 1.0 }
                    let env = 0.5 + 0.5 * sine(turns: amPhase)
                    amMod = 1.0 - amDepthCurrent * (1.0 - env)
                } else {
                    amMod = 1.0
                }

                sumL = bedL + (usesWarmRainVoicing ? texture : 0)
                sumR = bedR

                for i in 0..<pads.count {
                    let (pL, pR) = pads[i].nextStereo(sampleRate: srDouble, brightness: brightness, warmth: warmth, motion: motion)
                    sumL += pL * amMod
                    sumR += pR * amMod
                }

                bells = nextPulses(brightness: brightness)
                sumL += bells.0
                sumR += bells.1

                bowlBusGain += bowlBusCoeff * (targetBowlBus - bowlBusGain)
                if usesCrystalBowls {
                    if bowlSamplesUntilStrike <= 0 {
                        triggerCrystalBowlStrike(speakerVoicing: speakerVoicing)
                        bowlSamplesUntilStrike = max(64, Int((5.5 + Double(bowlRng.nextUnit()) * 6.0) * srDouble))
                    }
                    bowlSamplesUntilStrike -= 1
                }
                var excitation: Float = 0
                if bowlBusGain > 0.0001 {
                    for i in 0..<bowls.count {
                        let (bL, bR) = bowls[i].nextStereo(sampleRate: srDouble)
                        sumL += bL * bowlBusGain
                        sumR += bR * bowlBusGain
                        if richBowls { excitation += (bL + bR) * 0.5 }
                    }
                } else if targetBowlBus == 0 {
                    bowlBusGain = 0
                }

                if targetDetail > 0 || detailGain > 0 {
                    detailGain += gainCoeff * (targetDetail - detailGain)
                    if targetDetail == 0 && detailGain < 0.0001 { detailGain = 0 }
                    let (l, r) = details.sample(movement: bedGainMod)
                    sumL += l * detailGain
                    sumR += r * detailGain
                }
                if richBowls || resonanceGain > 0 {
                    resonanceGain += bowlBusCoeff * ((richBowls ? 1 : 0) - resonanceGain)
                    let tail = sympathetic.sample(excitation) * resonanceGain
                    sumL += tail
                    sumR += tail
                    if !richBowls && resonanceGain < 0.0001 {
                        resonanceGain = 0
                        sympathetic.reset()
                    }
                }
                if richTrain || woodGain > 0 {
                    woodGain += gainCoeff * ((richTrain ? 1 : 0) - woodGain)
                    let (l, r) = wood.sample(rate: srDouble)
                    sumL += l * woodGain
                    sumR += r * woodGain
                    if !richTrain && woodGain < 0.0001 {
                        woodGain = 0
                        wood = WoodenKnock()
                    }
                }

                if coastalMix != nil || coastGain > 0.0001 {
                    coastGain += gainCoeff * (targetCoast - coastGain)
                    let (l, r) = coast.sample(frame: musicFrame + frame, mode: control.mode,
                                              mix: coastalMix ?? CoastalMix(), progress: control.progress,
                                              pulse: Float(control.params.pulse))
                    let level = speakerVoicing ? coastGain * 0.55 : coastGain
                    sumL = sumL * (1 - 0.46 * coastGain) + l * level
                    sumR = sumR * (1 - 0.46 * coastGain) + r * level
                }
                sumL *= 1 - ownGain
                sumR *= 1 - ownGain
            }

            if usesOwn || ownGain > 0 {
                ownGain += gainCoeff * ((usesOwn ? 1 : 0) - ownGain)
                if usesOwn && ownGain > 0.9999 { ownGain = 1 }
                if !usesOwn && ownGain < 0.0001 { ownGain = 0 }
                let (l, r) = ownVoice.sample(lastOwn, frame: musicFrame + frame, speaker: speakerVoicing)
                if ownOnly { bells = nextPulses(brightness: brightness) }
                sumL += (l + bells.0) * ownGain
                sumR += (r + bells.1) * ownGain
            }

            // Subtle warm tape saturation before spatial network
            let saturated = softClip(SIMD2(sumL, sumR) * (1.0 + warmth * 0.25)) * 0.92
            var (fxL, fxR) = spaceFX.process(left: saturated[0], right: saturated[1], space: space)

            // Independent stereo binaural headphone layer added after spatial crossfeed to preserve L/R separation.
            binauralGain += binauralCoeff * (targetBinauralGain - binauralGain)
            if binauralGain > 0.0001 {
                binauralPhaseL += freqL / srDouble
                if binauralPhaseL >= 1.0 { binauralPhaseL -= 1.0 }
                binauralPhaseR += freqR / srDouble
                if binauralPhaseR >= 1.0 { binauralPhaseR -= 1.0 }
                fxL += sine(turns: binauralPhaseL) * binauralGain
                fxR += sine(turns: binauralPhaseR) * binauralGain
            } else if targetBinauralGain == 0 {
                binauralGain = 0
            }

            let lastResortTarget: Float = lastResortActive && Self.temporalThreeIsOn(sample: lastResortSample, samplesPerSecond: oneSecond) ? lastResortLevel : 0
            lastResortGain += lastResortCoeff * (lastResortTarget - lastResortGain)
            if lastResortGain > 0.0001 {
                lastResortPhase += Self.lastResortHz / srDouble
                if lastResortPhase >= 1.0 { lastResortPhase -= 1.0 }
                // A saturated sine: square-wave harmonics without the aliasing of a hard edge.
                let square = tanh(5.0 * sine(turns: lastResortPhase)) * lastResortGain
                fxL += square
                fxR += square
            }
            lastResortSample = lastResortActive ? (lastResortSample + 1) % (4 * oneSecond) : 0

            masterGain += gainCoeff * (targetMaster - masterGain)
            let out = softClip(SIMD2(fxL, fxR) * (masterGain * 1.15))
            left[frame] = out[0]
            right[frame] = out[1]
            let framePeak = max(abs(out[0]), abs(out[1]))
            if framePeak > blockPeak {
                blockPeak = framePeak
            }
        }

        if control.isPlaying {
            musicFrame += frameCount
            publishedPosition.withLockIfAvailable { position in
                position.notes = coast.noteCount
                position.drops = coast.dropCount
                position.cursor = MusicPosition(seconds: Double(musicFrame) / srDouble,
                                         chord: UInt16(truncatingIfNeeded: chordIndex), step: stepIndex,
                                         nextStep: Double(samplesUntilNextStep) / srDouble, seed: rng.state,
                                         ocean: oceanPhase, swell: oceanDriftPhase,
                                         breeze: breezePhase, drift: breezeDriftPhase)
            }
        }

        // Lock-free atomic telemetry publish (zero heap allocations, wait-free on audio thread).
        let clampedPeak = blockPeak.isFinite ? min(max(blockPeak, 0), 1) : 0
        isActiveAtomic.store(masterGain > 0.0005 || targetMaster > 0.0005, ordering: .relaxed)
        isBinauralAtomic.store(binauralActive && binauralGain > 0.0001, ordering: .relaxed)
        peakLevelBitsAtomic.store(clampedPeak.bitPattern, ordering: .relaxed)
        renderedBlocksAtomic.wrappingAdd(1, ordering: .relaxed)

        if control.analysisEnabled {
            analyser.processBlock(left: left, right: right, count: frameCount)
        }
    }

    @inline(__always)
    private func nextPulses(brightness: Float) -> (Float, Float) {
        var sum: (Float, Float) = (0, 0)
        for i in 0..<pulses.count {
            let (l, r) = pulses[i].nextStereo(sampleRate: srDouble, brightness: brightness)
            sum.0 += l
            sum.1 += r
        }
        return sum
    }

    private func triggerCrystalBowlStrike(speakerVoicing: Bool) {
        var targetSlot = 0
        var lowestEnv = bowls[0].currentEnvelope
        for i in 1..<bowls.count where bowls[i].currentEnvelope < lowestEnv {
            lowestEnv = bowls[i].currentEnvelope
            targetSlot = i
        }
        let pitchCount = Self.crystalBowlPitchesHz.count
        let shift = 1 + Int(bowlRng.nextUInt32() % UInt32(pitchCount - 1))
        let pitchIndex = (bowlLastPitchIndex + shift) % pitchCount
        bowlLastPitchIndex = pitchIndex

        let frequency = Self.crystalBowlPitchesHz[pitchIndex]
        let attackSeconds = 0.085 + bowlRng.nextUnit() * 0.065
        let decaySeconds = 3.0 + bowlRng.nextUnit() * 1.4
        let pan = 0.28 + bowlRng.nextUnit() * 0.44
        let level: Float = (speakerVoicing ? 0.16 : 0.12) + bowlRng.nextUnit() * 0.03
        let partialLevel: Float = speakerVoicing ? 0.22 : 0.09
        let partialDecaySeconds = decaySeconds * 0.34

        bowls[targetSlot].trigger(
            frequency: frequency,
            level: level,
            pan: pan,
            attackSeconds: attackSeconds,
            decaySeconds: decaySeconds,
            partialLevel: partialLevel,
            partialDecaySeconds: partialDecaySeconds,
            sampleRate: sampleRate
        )
    }
}

extension SoundscapeKernel {
    /// Alarm level at which the melodic chime gets the last-resort tone on top. The chime starts
    /// melodic because melodic waking sounds went with less reported grogginess (McFarlane et al.
    /// 2020, PLOS ONE, doi:10.1371/journal.pone.0215788). If that has not woken me, a 520 Hz
    /// square wave follows: it woke sleepers at lower volumes than high-pitched alarm tones
    /// (Bruck & Thomas 2009, Ear and Hearing, and the pitch and pattern study at
    /// https://vuir.vu.edu.au/2059/). Nearly all of that work comes from one group.
    static let lastResortLevel: Float = 0.6
    static let lastResortHz: Double = 520

    /// The temporal-3 pattern of evacuation alarms: three 0.5 s tones 0.5 s apart, then 1.5 s off,
    /// repeating every 4 s.
    static func temporalThreeIsOn(sample: Int, samplesPerSecond: Int) -> Bool {
        let position = sample % (4 * samplesPerSecond)
        return position < 3 * samplesPerSecond && position % samplesPerSecond < samplesPerSecond / 2
    }
}
