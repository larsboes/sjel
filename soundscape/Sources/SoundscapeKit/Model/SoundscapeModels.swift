import Foundation
import SwiftUI

/// 24-hour circadian profile used by Adaptive mode.
public struct CircadianProfile: Equatable, Sendable {
    public let phaseName: String
    public let underlyingMode: SoundscapeMode
    public let params: SoundscapeParams
    public let insight: String

    public static func current(
        for date: Date = Date(),
        calendar: Calendar = .current,
        health: HealthSleepSummary? = nil
    ) -> CircadianProfile {
        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        let h = Double(hour) + Double(minute) / 60.0
        let scale = health?.adaptiveEnergyScale ?? 1.0
        let healthNote = health?.adaptiveInsight

        func tuned(_ base: SoundscapeParams) -> SoundscapeParams {
            SoundscapeParams(
                warmth: base.warmth + (1.0 - scale) * 0.15,
                motion: base.motion * scale,
                density: base.density,
                space: base.space,
                pulse: base.pulse * scale,
                brightness: base.brightness * scale
            )
        }

        switch h {
        case 6.0..<9.5:
            return CircadianProfile(
                phaseName: "Morning Rise",
                underlyingMode: scale < 0.85 ? .study : .energize,
                params: tuned(SoundscapeParams(warmth: 0.56, motion: 0.64, density: 0.58, space: 0.50, pulse: 0.54, brightness: 0.60)),
                insight: healthNote ?? "Gentle upward momentum for morning ramp-up"
            )
        case 9.5..<13.0:
            return CircadianProfile(
                phaseName: "Peak Focus",
                underlyingMode: scale < 0.82 ? .binaural : .focus,
                params: tuned(SoundscapeMode.focus.defaultParams),
                insight: healthNote ?? "Steady cognitive clarity during peak morning hours"
            )
        case 13.0..<15.5:
            return CircadianProfile(
                phaseName: "Afternoon Lift",
                underlyingMode: scale < 0.85 ? .forest : .energize,
                params: tuned(SoundscapeParams(warmth: 0.60, motion: 0.58, density: 0.55, space: 0.52, pulse: 0.48, brightness: 0.54)),
                insight: healthNote ?? "Light rhythmic lift through the post-lunch dip"
            )
        case 15.5..<18.5:
            return CircadianProfile(
                phaseName: "Deep Study",
                underlyingMode: .study,
                params: tuned(SoundscapeMode.study.defaultParams),
                insight: healthNote ?? "Warm harmonic bed for sustained afternoon flow"
            )
        case 18.5..<21.5:
            return CircadianProfile(
                phaseName: "Evening Unwind",
                underlyingMode: scale < 0.85 ? .fireplace : .relax,
                params: tuned(SoundscapeMode.relax.defaultParams),
                insight: healthNote ?? "Slow breathing swells to release the day"
            )
        case 21.5..<23.5:
            return CircadianProfile(
                phaseName: "Wind Down",
                underlyingMode: .bedside,
                params: tuned(SoundscapeMode.bedside.defaultParams),
                insight: healthNote ?? "Low-brightness room tone preparing for sleep"
            )
        default:
            return CircadianProfile(
                phaseName: "Night Drift",
                underlyingMode: .sleep,
                params: tuned(SoundscapeMode.sleep.defaultParams),
                insight: healthNote ?? "Deep sub-warmth for uninterrupted rest"
            )
        }
    }
}

/// Top-level intent anchors for progressive disclosure in the player UI.
public enum SoundscapeAnchor: String, CaseIterable, Codable, Sendable, Identifiable {
    case adaptive
    case focus
    case unwind
    case nature
    case sleep

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .adaptive: "Adaptive"
        case .focus: "Focus"
        case .unwind: "Unwind"
        case .nature: "Nature"
        case .sleep: "Sleep"
        }
    }

    public var subtitle: String {
        switch self {
        case .adaptive: "Follows your circadian & recovery rhythm"
        case .focus: "Deep work, reading, masking, or momentum"
        case .unwind: "Soft calm, guided breath, or stillness"
        case .nature: "Filtered acoustic environments & blends"
        case .sleep: "90-min cycles, power naps, or headphone naps"
        }
    }

    public var systemImage: String {
        switch self {
        case .adaptive: "circle.hexagongrid"
        case .focus: "scope"
        case .unwind: "wind"
        case .nature: "leaf"
        case .sleep: "moon.stars"
        }
    }

    /// Sleep uses NightSound choices instead of a generic player mode.
    package var libraryModes: [SoundscapeMode] {
        self == .adaptive ? [.adaptive] : branches
    }

    /// The mode choices within a group.
    public var branches: [SoundscapeMode] {
        switch self {
        case .adaptive:
            []
        case .focus:
            [.focus, .binaural, .study, .energize, .cafe, .brownNoise, .transit]
        case .unwind:
            [.relax, .meditate, .nightSky]
        case .nature:
            [.rain, .ocean, .forest, .fireplace]
        case .sleep:
            []
        }
    }

    public var defaultMode: SoundscapeMode {
        switch self {
        case .adaptive: .adaptive
        case .focus: .focus
        case .unwind: .relax
        case .nature: .rain
        case .sleep: .sleep
        }
    }
}

/// Colored noise spectrum options for masking and sleep beds.
public enum NoiseSpectrum: String, CaseIterable, Codable, Sendable, Identifiable {
    case brown
    case pink
    case speechMask

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .brown: "Brown"
        case .pink: "Pink"
        case .speechMask: "Speech Mask"
        }
    }

    public var detail: String {
        switch self {
        case .brown: "Deep 1/f² low-frequency rumble"
        case .pink: "Balanced 1/f spectrum for sleep & focus"
        case .speechMask: "Warm mid-band curve that softens voices"
        }
    }
}

/// Spatial room acoustic presets for headphone listening (backed by PHASE & AVAudioUnitReverb).
/// Automatically bypassed whenever the stereo binaural layer is active to preserve L/R carrier purity.
public enum SpatialRoomPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case off
    case warmStudio
    case openSky
    case quietHall

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: "Off"
        case .warmStudio: "Warm Studio"
        case .openSky: "Open Sky"
        case .quietHall: "Quiet Hall"
        }
    }

    public var detail: String {
        switch self {
        case .off: "Direct stereo without room acoustics"
        case .warmStudio: "Intimate wood-paneled room warmth"
        case .openSky: "Airy wide outdoor diffusion"
        case .quietHall: "Deep serene acoustic hall"
        }
    }

    public var systemImage: String {
        switch self {
        case .off: "speaker.slash"
        case .warmStudio: "house"
        case .openSky: "cloud.sun"
        case .quietHall: "building.columns"
        }
    }

    /// Wet/dry blend percentage (`0...100`) for the `AVAudioUnitReverb` acoustic bus.
    public var reverbWetDryMix: Float {
        switch self {
        case .off: 0.0
        case .warmStudio: 14.0
        case .openSky: 20.0
        case .quietHall: 26.0
        }
    }
}

/// Speaker- and headphone-safe gentle amplitude modulation presets.
public enum AmplitudeModulationPreset: String, CaseIterable, Sendable, Identifiable {
    case off
    case alpha
    case focus
    case gamma

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: "Off"
        case .alpha: "10 Hz Alpha"
        case .focus: "14 Hz Focus"
        case .gamma: "40 Hz Gamma"
        }
    }

    public var rateHz: Double {
        switch self {
        case .off: 0
        case .alpha: 10.0
        case .focus: 14.0
        case .gamma: 40.0
        }
    }

    public var defaultDepth: Double {
        switch self {
        case .off: 0
        case .alpha: 0.12
        case .focus: 0.14
        case .gamma: 0.10
        }
    }
}

/// Primary listening intent, modeled after Endel-style adaptive modes and Sjel's Bedside.
public enum SoundscapeMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case adaptive
    case focus
    case binaural
    case study
    case energize
    case transit
    case cafe
    case brownNoise
    case relax
    case meditate
    case nightSky
    case rain
    case ocean
    case forest
    case fireplace
    case sleep
    case bedside

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .adaptive: "Adaptive"
        case .focus: "Focus"
        case .binaural: "Deep Flow"
        case .study: "Study"
        case .energize: "Energize"
        case .transit: "Transit"
        case .cafe: "Café"
        case .brownNoise: "Brown Noise"
        case .relax: "Relax"
        case .meditate: "Meditate"
        case .nightSky: "Night Sky"
        case .rain: "Rain"
        case .ocean: "Ocean"
        case .forest: "Forest"
        case .fireplace: "Fireplace"
        case .sleep: "Sleep"
        case .bedside: "Bedside"
        }
    }

    public var subtitle: String {
        switch self {
        case .adaptive: "Follows your circadian & recovery rhythm"
        case .focus: "Steady pulse & warm harmonic clarity"
        case .binaural: "Alpha/theta stereo entrainment & lock-in"
        case .study: "Soft felt-like chords & quiet room air"
        case .energize: "Uplifting momentum & bright airy motion"
        case .transit: "Warm cabin masking & grounding fifths"
        case .cafe: "Warm corner-table room tone & soft chimes"
        case .brownNoise: "Deep velvety low-frequency masking"
        case .relax: "Slow breathing swells & open fifths"
        case .meditate: "Beatless singing-bowl shimmer & presence"
        case .nightSky: "Wide cosmic fifths & distant glass chimes"
        case .rain: "Filtered rainfall, droplets & distant thunder"
        case .ocean: "Rolling coastal surf & deep tidal swell"
        case .forest: "Canopy breeze, woodwinds & twilight air"
        case .fireplace: "Hearth embers, soft crackle & amber warmth"
        case .sleep: "Deep sub-warmth & gentle drift"
        case .bedside: "Room tone with wind-down & dawn"
        }
    }

    public var systemImage: String {
        switch self {
        case .adaptive: "circle.hexagongrid"
        case .focus: "scope"
        case .binaural: "waveform.path.ecg"
        case .study: "book.closed"
        case .energize: "bolt"
        case .transit: "tram.fill"
        case .cafe: "cup.and.saucer.fill"
        case .brownNoise: "waveform"
        case .relax: "wind"
        case .meditate: "sparkles"
        case .nightSky: "moon.haze.fill"
        case .rain: "cloud.rain"
        case .ocean: "water.waves"
        case .forest: "leaf"
        case .fireplace: "flame"
        case .sleep: "moon.stars"
        case .bedside: "bed.double"
        }
    }

    package var supportsHold: Bool { self != .adaptive && anchor != .sleep }

    public var anchor: SoundscapeAnchor {
        switch self {
        case .adaptive:
            .adaptive
        case .focus, .binaural, .study, .energize, .transit, .cafe, .brownNoise:
            .focus
        case .relax, .meditate, .nightSky:
            .unwind
        case .rain, .ocean, .forest, .fireplace:
            .nature
        case .sleep, .bedside:
            .sleep
        }
    }

    public var defaultParams: SoundscapeParams {
        switch self {
        case .adaptive:
            CircadianProfile.current().params
        case .focus:
            SoundscapeParams(warmth: 0.66, motion: 0.42, density: 0.56, space: 0.52, pulse: 0.38, brightness: 0.44)
        case .binaural:
            SoundscapeParams(warmth: 0.68, motion: 0.36, density: 0.60, space: 0.64, pulse: 0.34, brightness: 0.42)
        case .study:
            SoundscapeParams(warmth: 0.80, motion: 0.28, density: 0.44, space: 0.60, pulse: 0.14, brightness: 0.28)
        case .energize:
            SoundscapeParams(warmth: 0.52, motion: 0.68, density: 0.64, space: 0.48, pulse: 0.66, brightness: 0.64)
        case .transit:
            SoundscapeParams(warmth: 0.84, motion: 0.38, density: 0.58, space: 0.62, pulse: 0.18, brightness: 0.28)
        case .cafe:
            SoundscapeParams(warmth: 0.80, motion: 0.44, density: 0.48, space: 0.54, pulse: 0.22, brightness: 0.36)
        case .brownNoise:
            SoundscapeParams(warmth: 0.94, motion: 0.22, density: 0.12, space: 0.48, pulse: 0.0, brightness: 0.18)
        case .relax:
            SoundscapeParams(warmth: 0.78, motion: 0.58, density: 0.48, space: 0.74, pulse: 0.14, brightness: 0.36)
        case .meditate:
            SoundscapeParams(warmth: 0.82, motion: 0.48, density: 0.42, space: 0.86, pulse: 0.0, brightness: 0.32)
        case .nightSky:
            SoundscapeParams(warmth: 0.78, motion: 0.42, density: 0.52, space: 0.92, pulse: 0.08, brightness: 0.30)
        case .rain:
            SoundscapeParams(warmth: 0.74, motion: 0.52, density: 0.26, space: 0.78, pulse: 0.0, brightness: 0.44)
        case .ocean:
            SoundscapeParams(warmth: 0.72, motion: 0.64, density: 0.38, space: 0.82, pulse: 0.0, brightness: 0.38)
        case .forest:
            SoundscapeParams(warmth: 0.70, motion: 0.56, density: 0.44, space: 0.84, pulse: 0.08, brightness: 0.46)
        case .fireplace:
            SoundscapeParams(warmth: 0.90, motion: 0.42, density: 0.36, space: 0.62, pulse: 0.0, brightness: 0.30)
        case .sleep:
            SoundscapeParams(warmth: 0.92, motion: 0.26, density: 0.34, space: 0.80, pulse: 0.0, brightness: 0.14)
        case .bedside:
            SoundscapeParams(warmth: 0.85, motion: 0.32, density: 0.42, space: 0.74, pulse: 0.0, brightness: 0.22)
        }
    }

    public var accentColor: Color {
        switch self {
        case .adaptive: Color(red: 0.64, green: 0.76, blue: 0.98)
        case .focus: Color(red: 0.36, green: 0.68, blue: 0.98)
        case .binaural: Color(red: 0.46, green: 0.54, blue: 0.98)
        case .study: Color(red: 0.94, green: 0.76, blue: 0.40)
        case .energize: Color(red: 0.98, green: 0.48, blue: 0.34)
        case .transit: Color(red: 0.42, green: 0.78, blue: 0.92)
        case .cafe: Color(red: 0.88, green: 0.66, blue: 0.42)
        case .brownNoise: Color(red: 0.72, green: 0.56, blue: 0.44)
        case .relax: Color(red: 0.34, green: 0.84, blue: 0.70)
        case .meditate: Color(red: 0.50, green: 0.86, blue: 0.58)
        case .nightSky: Color(red: 0.52, green: 0.60, blue: 0.96)
        case .rain: Color(red: 0.46, green: 0.64, blue: 0.92)
        case .ocean: Color(red: 0.24, green: 0.78, blue: 0.88)
        case .forest: Color(red: 0.38, green: 0.82, blue: 0.52)
        case .fireplace: Color(red: 0.98, green: 0.56, blue: 0.26)
        case .sleep: Color(red: 0.54, green: 0.48, blue: 0.94)
        case .bedside: Color(red: 0.94, green: 0.60, blue: 0.42)
        }
    }

    public var secondaryColor: Color {
        switch self {
        case .adaptive: Color(red: 0.20, green: 0.28, blue: 0.54)
        case .focus: Color(red: 0.14, green: 0.30, blue: 0.68)
        case .binaural: Color(red: 0.18, green: 0.20, blue: 0.58)
        case .study: Color(red: 0.44, green: 0.30, blue: 0.12)
        case .energize: Color(red: 0.54, green: 0.18, blue: 0.16)
        case .transit: Color(red: 0.14, green: 0.36, blue: 0.48)
        case .cafe: Color(red: 0.38, green: 0.24, blue: 0.14)
        case .brownNoise: Color(red: 0.28, green: 0.20, blue: 0.16)
        case .relax: Color(red: 0.14, green: 0.44, blue: 0.48)
        case .meditate: Color(red: 0.14, green: 0.40, blue: 0.28)
        case .nightSky: Color(red: 0.12, green: 0.16, blue: 0.42)
        case .rain: Color(red: 0.16, green: 0.26, blue: 0.48)
        case .ocean: Color(red: 0.08, green: 0.28, blue: 0.44)
        case .forest: Color(red: 0.10, green: 0.34, blue: 0.20)
        case .fireplace: Color(red: 0.48, green: 0.18, blue: 0.08)
        case .sleep: Color(red: 0.16, green: 0.14, blue: 0.44)
        case .bedside: Color(red: 0.46, green: 0.22, blue: 0.18)
        }
    }
}

/// Distinct ambient room characters for Bedside mode.
public enum BedsideRoom: String, CaseIterable, Codable, Sendable, Identifiable {
    case warmRain
    case nightTrain
    case duskRoom
    case crystalBowls
    case resonantBowls
    case woodenTrain
    case rainOnGlass

    enum Voice { case warmRain, nightTrain, duskRoom, crystalBowls }

    var voice: Voice {
        switch self {
        case .warmRain, .rainOnGlass: .warmRain
        case .nightTrain, .woodenTrain: .nightTrain
        case .duskRoom: .duskRoom
        case .crystalBowls, .resonantBowls: .crystalBowls
        }
    }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .warmRain: "Warm Rain"
        case .rainOnGlass: "Rain on Glass"
        case .nightTrain: "Night Train"
        case .duskRoom: "Dusk Room"
        case .crystalBowls: "Crystal Bowls"
        case .resonantBowls: "Resonant Bowls"
        case .woodenTrain: "Wooden Train"
        }
    }

    public var detail: String {
        switch self {
        case .warmRain: "Soft filtered rain wash & gentle droplets"
        case .rainOnGlass: "Warm rain with quiet taps against the window"
        case .nightTrain: "Low rhythmic rail cadence & cabin air"
        case .duskRoom: "Quiet vinyl air & deep resonant drone"
        case .crystalBowls: "Sparse resonant quartz strikes & overlapping tails"
        case .resonantBowls: "Crystal bowls with a longer, gently beating tail"
        case .woodenTrain: "Night train with a soft wooden knock"
        }
    }
}

/// Six continuous parameters shaping the live synthesis (0...1).
public struct SoundscapeParams: Codable, Equatable, Sendable {
    public var warmth: Double
    public var motion: Double
    public var density: Double
    public var space: Double
    public var pulse: Double
    public var brightness: Double

    public init(
        warmth: Double = 0.65,
        motion: Double = 0.45,
        density: Double = 0.50,
        space: Double = 0.55,
        pulse: Double = 0.30,
        brightness: Double = 0.40
    ) {
        self.warmth = Self.clamp(warmth)
        self.motion = Self.clamp(motion)
        self.density = Self.clamp(density)
        self.space = Self.clamp(space)
        self.pulse = Self.clamp(pulse)
        self.brightness = Self.clamp(brightness)
    }

    private static func clamp(_ value: Double) -> Double {
        min(max(value, 0.0), 1.0)
    }
}

/// Independent blendable atmospheric layers, colored noise spectrum, AM modulation, and headphone-only binaural layer.
public struct SoundscapeLayerMix: Codable, Equatable, Sendable {
    package var detail: NatureDetail?
    public var isCustomActive: Bool
    public var rain: Double
    public var ocean: Double
    public var fire: Double
    public var wind: Double
    public var brownNoise: Double
    public var thunder: Double
    public var chimes: Double
    public var droplets: Double
    public var harmonics: Double
    public var binauralHz: Double
    /// Independent stereo binaural headphone layer (off by default, requires stereo headphones).
    public var binauralEnabled: Bool
    public var binauralLevel: Double
    public var binauralCarrierHz: Double
    public var binauralBeatHz: Double
    /// Colored noise bed spectrum for masking & custom noise layers.
    public var noiseSpectrum: NoiseSpectrum
    /// Gentle amplitude modulation (works on both speakers and headphones).
    public var amEnabled: Bool
    public var amRateHz: Double
    public var amDepth: Double

    public init(
        isCustomActive: Bool = false,
        rain: Double = 0.0,
        ocean: Double = 0.0,
        fire: Double = 0.0,
        wind: Double = 0.0,
        brownNoise: Double = 0.0,
        thunder: Double = 0.0,
        chimes: Double = 0.0,
        droplets: Double = 0.0,
        harmonics: Double = 0.85,
        binauralHz: Double = 0.0,
        binauralEnabled: Bool = false,
        binauralLevel: Double = 0.28,
        binauralCarrierHz: Double = 180.0,
        binauralBeatHz: Double = 10.0,
        noiseSpectrum: NoiseSpectrum = .brown,
        amEnabled: Bool = false,
        amRateHz: Double = 14.0,
        amDepth: Double = 0.12
    ) {
        self.isCustomActive = isCustomActive
        self.rain = min(max(rain, 0), 1)
        self.ocean = min(max(ocean, 0), 1)
        self.fire = min(max(fire, 0), 1)
        self.wind = min(max(wind, 0), 1)
        self.brownNoise = min(max(brownNoise, 0), 1)
        self.thunder = min(max(thunder, 0), 1)
        self.chimes = min(max(chimes, 0), 1)
        self.droplets = min(max(droplets, 0), 1)
        self.harmonics = min(max(harmonics, 0), 1)
        self.binauralHz = min(max(binauralHz, 0), 20)
        self.binauralEnabled = binauralEnabled
        self.binauralLevel = min(max(binauralLevel, 0), 1)
        self.binauralCarrierHz = min(max(binauralCarrierHz, 90), 360)
        self.binauralBeatHz = min(max(binauralBeatHz, 1), 24)
        self.noiseSpectrum = noiseSpectrum
        self.amEnabled = amEnabled
        self.amRateHz = min(max(amRateHz, 4), 45)
        self.amDepth = min(max(amDepth, 0), 0.22)
    }

    public var amPreset: AmplitudeModulationPreset {
        get {
            guard amEnabled else { return .off }
            if amRateHz < 12.0 { return .alpha }
            if amRateHz < 24.0 { return .focus }
            return .gamma
        }
        set {
            if newValue == .off {
                amEnabled = false
            } else {
                amEnabled = true
                amRateHz = newValue.rateHz
                amDepth = newValue.defaultDepth
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case detail, isCustomActive, rain, ocean, fire, wind, brownNoise, thunder, chimes, droplets, harmonics, binauralHz
        case binauralEnabled, binauralLevel, binauralCarrierHz, binauralBeatHz
        case noiseSpectrum, amEnabled, amRateHz, amDepth
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isCustomActive: try c.decodeIfPresent(Bool.self, forKey: .isCustomActive) ?? false,
            rain: try c.decodeIfPresent(Double.self, forKey: .rain) ?? 0.0,
            ocean: try c.decodeIfPresent(Double.self, forKey: .ocean) ?? 0.0,
            fire: try c.decodeIfPresent(Double.self, forKey: .fire) ?? 0.0,
            wind: try c.decodeIfPresent(Double.self, forKey: .wind) ?? 0.0,
            brownNoise: try c.decodeIfPresent(Double.self, forKey: .brownNoise) ?? 0.0,
            thunder: try c.decodeIfPresent(Double.self, forKey: .thunder) ?? 0.0,
            chimes: try c.decodeIfPresent(Double.self, forKey: .chimes) ?? 0.0,
            droplets: try c.decodeIfPresent(Double.self, forKey: .droplets) ?? 0.0,
            harmonics: try c.decodeIfPresent(Double.self, forKey: .harmonics) ?? 0.85,
            binauralHz: try c.decodeIfPresent(Double.self, forKey: .binauralHz) ?? 0.0,
            binauralEnabled: try c.decodeIfPresent(Bool.self, forKey: .binauralEnabled) ?? false,
            binauralLevel: try c.decodeIfPresent(Double.self, forKey: .binauralLevel) ?? 0.28,
            binauralCarrierHz: try c.decodeIfPresent(Double.self, forKey: .binauralCarrierHz) ?? 180.0,
            binauralBeatHz: try c.decodeIfPresent(Double.self, forKey: .binauralBeatHz) ?? 10.0,
            noiseSpectrum: try c.decodeIfPresent(NoiseSpectrum.self, forKey: .noiseSpectrum) ?? .brown,
            amEnabled: try c.decodeIfPresent(Bool.self, forKey: .amEnabled) ?? false,
            amRateHz: try c.decodeIfPresent(Double.self, forKey: .amRateHz) ?? 14.0,
            amDepth: try c.decodeIfPresent(Double.self, forKey: .amDepth) ?? 0.12
        )
        detail = try c.decodeIfPresent(NatureDetail.self, forKey: .detail)
    }
}

/// Live heart-rate & motion cadence context used to gently entrain pulse & warmth.
public struct BiometricContext: Equatable, Sendable {
    public var heartRateBpm: Double?
    public var motionCadence: Double?
    public var updatedAt: Date

    public init(heartRateBpm: Double? = nil, motionCadence: Double? = nil, updatedAt: Date = Date()) {
        self.heartRateBpm = heartRateBpm
        self.motionCadence = motionCadence
        self.updatedAt = updatedAt
    }

    /// 0.80...1.20 tempo/pulse multiplier derived from heart rate & movement.
    public var pulseScale: Double {
        var scale = 1.0
        if let hr = heartRateBpm {
            scale += (min(max(hr, 52), 115) - 70.0) / 225.0
        }
        if let motion = motionCadence {
            scale += (min(max(motion, 0), 1) - 0.25) * 0.14
        }
        return min(max(scale, 0.80), 1.20)
    }
}

/// Pomodoro-style Focus / Break alternating flow state.
public struct FlowCycleState: Equatable, Sendable {
    public var isEnabled: Bool
    public var isBreak: Bool
    public var completedFocusBlocks: Int
    public var focusMinutes: Int
    public var breakMinutes: Int

    public init(
        isEnabled: Bool = false,
        isBreak: Bool = false,
        completedFocusBlocks: Int = 0,
        focusMinutes: Int = 25,
        breakMinutes: Int = 5
    ) {
        self.isEnabled = isEnabled
        self.isBreak = isBreak
        self.completedFocusBlocks = completedFocusBlocks
        self.focusMinutes = focusMinutes
        self.breakMinutes = breakMinutes
    }
}

/// Musical/energy arc phase across a timed session.
public enum ArcPhase: String, Codable, Sendable {
    case easeIn
    case steady
    case ebb
    case windDown
    case dawn

    public var label: String {
        switch self {
        case .easeIn: "Ease In"
        case .steady: "Steady"
        case .ebb: "Ebb"
        case .windDown: "Wind Down"
        case .dawn: "Dawn"
        }
    }
}

/// Timed session state that preserves elapsed checkpoints across pauses.
public struct SoundscapeSession: Codable, Equatable, Sendable {
    public var durationSeconds: TimeInterval?
    public var elapsedSeconds: TimeInterval
    public var dawnEnabled: Bool

    public init(durationSeconds: TimeInterval? = nil, elapsedSeconds: TimeInterval = 0, dawnEnabled: Bool = false) {
        self.durationSeconds = durationSeconds
        self.elapsedSeconds = max(0, elapsedSeconds)
        self.dawnEnabled = dawnEnabled
    }

    public var progress: Double {
        guard let durationSeconds, durationSeconds > 0 else { return 0 }
        return min(max(elapsedSeconds / durationSeconds, 0), 1)
    }

    public var remainingSeconds: TimeInterval? {
        guard let durationSeconds else { return nil }
        return max(0, durationSeconds - elapsedSeconds)
    }

    /// True when `seconds` more reach the next whole second or the end. Between those, no countdown changes.
    func showsChange(after seconds: TimeInterval) -> Bool {
        let elapsed = elapsedSeconds + seconds
        return elapsed.rounded(.down) > elapsedSeconds.rounded(.down) || elapsed >= durationSeconds ?? .infinity
    }

    public var isFinished: Bool {
        guard let durationSeconds else { return false }
        return elapsedSeconds >= durationSeconds
    }

    public func phase(for mode: SoundscapeMode) -> ArcPhase {
        guard let durationSeconds, durationSeconds > 0 else {
            return mode == .bedside ? .windDown : .steady
        }
        let p = progress
        if mode == .bedside {
            if dawnEnabled && p >= 0.85 {
                return .dawn
            }
            return p < 0.35 ? .windDown : .steady
        }
        if p < 0.12 { return .easeIn }
        if p > 0.85 { return .ebb }
        return .steady
    }

    /// Smooth amplitude/density envelope multiplier for the current arc position.
    public func arcEnvelope(for mode: SoundscapeMode) -> Double {
        guard let durationSeconds, durationSeconds > 0 else { return 1.0 }
        let p = progress
        if mode == .bedside {
            if dawnEnabled && p >= 0.85 {
                let dawnT = (p - 0.85) / 0.15
                return 0.65 + 0.35 * dawnT
            }
            if !dawnEnabled && p > 0.95 {
                return max(0, (1.0 - p) / 0.05)
            }
            return 1.0
        }
        if p < 0.08 {
            return 0.55 + 0.45 * (p / 0.08)
        }
        if p > 0.90 {
            return max(0, (1.0 - p) / 0.10)
        }
        return 1.0
    }
}

/// Snapshot of the current audio output route (headphone-only wake-up & stereo binaural gating).
public struct AudioRouteStatus: Equatable, Sendable {
    public let outputName: String
    public let isHeadphones: Bool
    public let channelCount: Int

    public var isStereoHeadphones: Bool {
        isHeadphones && channelCount >= 2
    }

    public init(outputName: String = "System Output", isHeadphones: Bool = false, channelCount: Int = 2) {
        self.outputName = outputName
        self.isHeadphones = isHeadphones
        self.channelCount = max(0, channelCount)
    }
}

/// Saved configuration for repeating the last timed session.
public struct SavedSessionPreset: Codable, Equatable, Sendable {
    public let mode: SoundscapeMode
    public let bedsideRoom: BedsideRoom
    public let params: SoundscapeParams
    public let durationSeconds: TimeInterval
    public let dawnEnabled: Bool
    var own: OwnSound?
    var ownID: UUID?
}

/// User-saved custom mix preset.
public struct SoundscapeCustomPreset: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var mode: SoundscapeMode
    public var bedsideRoom: BedsideRoom
    public var params: SoundscapeParams
    public var createdAt: Date
    package struct Moment: Codable, Equatable, Sendable {
        package let chord: UInt16
        package let layers: SoundscapeLayerMix
    }
    package var coast: CoastalMix?
    package var detail: NatureDetail?
    package var moment: Moment?
    /// The parts of an own sound. Nil is a saved mix of the mode. Files from before own sounds have no such key.
    public var own: OwnSound?

    public init(
        id: UUID = UUID(),
        name: String,
        mode: SoundscapeMode,
        bedsideRoom: BedsideRoom,
        params: SoundscapeParams,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.mode = mode
        self.bedsideRoom = bedsideRoom
        self.params = params
        self.createdAt = createdAt
    }
}
