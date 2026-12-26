@preconcurrency import AVFoundation
import Foundation
import simd
#if canImport(PHASE)
@preconcurrency import PHASE
#endif

/// Reason why spatial room acoustics are currently bypassed.
public enum SpatialAcousticBypassReason: String, Equatable, Sendable {
    case presetOff
    case requiresHeadphones
    case binauralExclusivity
}

/// Cross-platform acoustic reverb family corresponding to `PHASEReverbPreset` and `AVAudioUnitReverbPreset`.
public enum SpatialReverbKind: String, Equatable, Sendable {
    case none
    case smallRoom
    case largeRoom
    case mediumHall
}

/// Acoustic scene parameters for a `SpatialRoomPreset`.
public struct SpatialRoomAcousticSpec: Equatable, Sendable {
    public let preset: SpatialRoomPreset
    public let reverbKind: SpatialReverbKind
    /// Ambient source position in meters relative to the listener at the origin.
    public let sourcePosition: SIMD3<Float>
    public let reverbWetDryMix: Float

    public init(
        preset: SpatialRoomPreset,
        reverbKind: SpatialReverbKind,
        sourcePosition: SIMD3<Float>,
        reverbWetDryMix: Float
    ) {
        self.preset = preset
        self.reverbKind = reverbKind
        self.sourcePosition = sourcePosition
        self.reverbWetDryMix = reverbWetDryMix
    }

    public static func spec(for preset: SpatialRoomPreset) -> SpatialRoomAcousticSpec {
        switch preset {
        case .off:
            SpatialRoomAcousticSpec(
                preset: .off,
                reverbKind: .none,
                sourcePosition: SIMD3<Float>(0, 0, -1.0),
                reverbWetDryMix: 0.0
            )
        case .warmStudio:
            SpatialRoomAcousticSpec(
                preset: .warmStudio,
                reverbKind: .smallRoom,
                sourcePosition: SIMD3<Float>(0, 0.2, -1.6),
                reverbWetDryMix: preset.reverbWetDryMix
            )
        case .openSky:
            SpatialRoomAcousticSpec(
                preset: .openSky,
                reverbKind: .largeRoom,
                sourcePosition: SIMD3<Float>(0, 1.4, -3.2),
                reverbWetDryMix: preset.reverbWetDryMix
            )
        case .quietHall:
            SpatialRoomAcousticSpec(
                preset: .quietHall,
                reverbKind: .mediumHall,
                sourcePosition: SIMD3<Float>(0, 0.8, -4.5),
                reverbWetDryMix: preset.reverbWetDryMix
            )
        }
    }
}

/// Pure-Swift spatial gating & preset resolution for deterministic unit testing and runtime control.
/// Enforces the critical invariant that `PHASE` and spatial reverb MUST bypass whenever stereo binaural
/// entrainment is active so independent L/R carriers never cross-bleed.
public struct SpatialAcousticDecision: Equatable, Sendable {
    public let requestedPreset: SpatialRoomPreset
    public let effectivePreset: SpatialRoomPreset
    public let isSpatialActive: Bool
    public let isPhaseEngineActive: Bool
    public let bypassReason: SpatialAcousticBypassReason?
    public let reverbWetDryMix: Float
    public let acousticSpec: SpatialRoomAcousticSpec

    public init(
        requestedPreset: SpatialRoomPreset,
        effectivePreset: SpatialRoomPreset,
        isSpatialActive: Bool,
        isPhaseEngineActive: Bool,
        bypassReason: SpatialAcousticBypassReason?,
        reverbWetDryMix: Float,
        acousticSpec: SpatialRoomAcousticSpec
    ) {
        self.requestedPreset = requestedPreset
        self.effectivePreset = effectivePreset
        self.isSpatialActive = isSpatialActive
        self.isPhaseEngineActive = isPhaseEngineActive
        self.bypassReason = bypassReason
        self.reverbWetDryMix = reverbWetDryMix
        self.acousticSpec = acousticSpec
    }

    public static func resolve(
        requestedPreset: SpatialRoomPreset,
        isHeadphones: Bool,
        isBinauralActive: Bool,
        isPlaying: Bool = true
    ) -> SpatialAcousticDecision {
        guard requestedPreset != .off else {
            let offSpec = SpatialRoomAcousticSpec.spec(for: .off)
            return SpatialAcousticDecision(
                requestedPreset: .off,
                effectivePreset: .off,
                isSpatialActive: false,
                isPhaseEngineActive: false,
                bypassReason: .presetOff,
                reverbWetDryMix: 0,
                acousticSpec: offSpec
            )
        }

        // CRITICAL INVARIANT: never allow PHASE or spatial room reverb to run while binaural carriers
        // are active on stereo headphones, preventing cross-channel bleed.
        if isBinauralActive {
            let offSpec = SpatialRoomAcousticSpec.spec(for: .off)
            return SpatialAcousticDecision(
                requestedPreset: requestedPreset,
                effectivePreset: .off,
                isSpatialActive: false,
                isPhaseEngineActive: false,
                bypassReason: .binauralExclusivity,
                reverbWetDryMix: 0,
                acousticSpec: offSpec
            )
        }

        guard isHeadphones else {
            let offSpec = SpatialRoomAcousticSpec.spec(for: .off)
            return SpatialAcousticDecision(
                requestedPreset: requestedPreset,
                effectivePreset: .off,
                isSpatialActive: false,
                isPhaseEngineActive: false,
                bypassReason: .requiresHeadphones,
                reverbWetDryMix: 0,
                acousticSpec: offSpec
            )
        }

        let spec = SpatialRoomAcousticSpec.spec(for: requestedPreset)
        return SpatialAcousticDecision(
            requestedPreset: requestedPreset,
            effectivePreset: requestedPreset,
            isSpatialActive: true,
            isPhaseEngineActive: isPlaying,
            bypassReason: nil,
            reverbWetDryMix: spec.reverbWetDryMix,
            acousticSpec: spec
        )
    }
}

extension SpatialRoomPreset {
    /// Factory preset used by the companion `AVAudioUnitReverb` bus.
    public var avReverbPreset: AVAudioUnitReverbPreset {
        switch self {
        case .off: .mediumHall
        case .warmStudio: .smallRoom
        case .openSky: .largeRoom2
        case .quietHall: .mediumHall
        }
    }

    #if canImport(PHASE)
    /// Matching `PHASE` acoustic reverb environment preset.
    public var phaseReverbPreset: PHASEReverbPreset {
        switch self {
        case .off: .none
        case .warmStudio: .smallRoom
        case .openSky: .largeRoom2
        case .quietHall: .mediumHall
        }
    }
    #endif
}

/// Manages an optional `PHASEEngine` acoustic scene alongside `AVAudioEngine`, falling back
/// cleanly to a no-op if hardware, simulator, or watchOS cannot start PHASE.
@MainActor
public final class PHASESpatialController {
    public private(set) var lastDecision: SpatialAcousticDecision = .resolve(
        requestedPreset: .off,
        isHeadphones: false,
        isBinauralActive: false,
        isPlaying: false
    )
    public private(set) var isEngineRunning: Bool = false
    public private(set) var isAvailable: Bool

    private let allowHardwareEngine: Bool

    #if canImport(PHASE)
    private var engine: PHASEEngine?
    private var listener: PHASEListener?
    private var source: PHASESource?
    #endif

    public init(allowHardwareEngine: Bool = true) {
        self.allowHardwareEngine = allowHardwareEngine
        #if canImport(PHASE)
        self.isAvailable = allowHardwareEngine
        #else
        self.isAvailable = false
        #endif
    }

    private var isRunningTests: Bool {
        NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.processName.contains("testing")
    }

    /// Applies `decision` to the PHASE acoustic scene, suspending immediately whenever spatialization
    /// is bypassed (including binaural exclusivity or non-headphone routes).
    public func apply(_ decision: SpatialAcousticDecision) {
        lastDecision = decision

        guard decision.isPhaseEngineActive else {
            suspend()
            return
        }

        #if canImport(PHASE)
        guard allowHardwareEngine, isAvailable, !isRunningTests else {
            isEngineRunning = false
            return
        }

        do {
            let engine = try ensureScene()
            engine.outputSpatializationMode = .alwaysUseBinaural
            engine.defaultReverbPreset = decision.effectivePreset.phaseReverbPreset
            if let source {
                source.transform = Self.translationMatrix(decision.acousticSpec.sourcePosition)
            }
            if engine.renderingState != .started {
                try engine.start()
            }
            isEngineRunning = engine.renderingState == .started
        } catch {
            isEngineRunning = false
            isAvailable = false
        }
        #else
        isEngineRunning = false
        #endif
    }

    /// Pauses PHASE immediately so it cannot color audio (e.g. while binaural carriers are active).
    public func suspend() {
        #if canImport(PHASE)
        if let engine {
            engine.defaultReverbPreset = .none
            if engine.renderingState == .started {
                engine.pause()
            }
        }
        #endif
        isEngineRunning = false
    }

    /// Stops and releases PHASE engine resources.
    public func stop() {
        #if canImport(PHASE)
        engine?.stop()
        engine = nil
        listener = nil
        source = nil
        #endif
        isEngineRunning = false
    }

    #if canImport(PHASE)
    private func ensureScene() throws -> PHASEEngine {
        if let engine {
            return engine
        }
        let created = PHASEEngine(updateMode: .automatic)
        created.unitsPerMeter = 1.0
        created.unitsPerSecond = 1.0
        created.outputSpatializationMode = .alwaysUseBinaural
        created.defaultReverbPreset = .none

        let listener = PHASEListener(engine: created)
        listener.transform = matrix_identity_float4x4
        try created.rootObject.addChild(listener)

        let source = PHASESource(engine: created)
        source.transform = Self.translationMatrix(SIMD3<Float>(0, 0.2, -1.6))
        try created.rootObject.addChild(source)

        self.engine = created
        self.listener = listener
        self.source = source
        return created
    }

    private static func translationMatrix(_ position: SIMD3<Float>) -> simd_float4x4 {
        var matrix = matrix_identity_float4x4
        matrix.columns.3 = SIMD4<Float>(position.x, position.y, position.z, 1.0)
        return matrix
    }
    #endif
}
