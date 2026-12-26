import Foundation
import os

/// Stack-allocated 8-band frequency envelope buffer (zero heap allocation/free on the real-time audio thread).
public struct BandLevels: Sendable, Equatable {
    public var b0: Float = 0
    public var b1: Float = 0
    public var b2: Float = 0
    public var b3: Float = 0
    public var b4: Float = 0
    public var b5: Float = 0
    public var b6: Float = 0
    public var b7: Float = 0

    public static let count = 8

    public init(
        _ b0: Float = 0, _ b1: Float = 0, _ b2: Float = 0, _ b3: Float = 0,
        _ b4: Float = 0, _ b5: Float = 0, _ b6: Float = 0, _ b7: Float = 0
    ) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.b3 = b3
        self.b4 = b4; self.b5 = b5; self.b6 = b6; self.b7 = b7
    }

    public init(array: [Float]) {
        self.init(
            array.count > 0 ? array[0] : 0,
            array.count > 1 ? array[1] : 0,
            array.count > 2 ? array[2] : 0,
            array.count > 3 ? array[3] : 0,
            array.count > 4 ? array[4] : 0,
            array.count > 5 ? array[5] : 0,
            array.count > 6 ? array[6] : 0,
            array.count > 7 ? array[7] : 0
        )
    }

    @inline(__always)
    public subscript(index: Int) -> Float {
        get {
            switch index {
            case 0: b0
            case 1: b1
            case 2: b2
            case 3: b3
            case 4: b4
            case 5: b5
            case 6: b6
            case 7: b7
            default: 0
            }
        }
        set {
            switch index {
            case 0: b0 = newValue
            case 1: b1 = newValue
            case 2: b2 = newValue
            case 3: b3 = newValue
            case 4: b4 = newValue
            case 5: b5 = newValue
            case 6: b6 = newValue
            case 7: b7 = newValue
            default: break
            }
        }
    }

    public var array: [Float] { [b0, b1, b2, b3, b4, b5, b6, b7] }

    public func smoothed(towards target: BandLevels, alpha: Float) -> BandLevels {
        let keep = 1 - alpha
        return BandLevels(
            b0 * keep + target.b0 * alpha,
            b1 * keep + target.b1 * alpha,
            b2 * keep + target.b2 * alpha,
            b3 * keep + target.b3 * alpha,
            b4 * keep + target.b4 * alpha,
            b5 * keep + target.b5 * alpha,
            b6 * keep + target.b6 * alpha,
            b7 * keep + target.b7 * alpha
        )
    }
}

/// Thread-safe 8-band energy & RMS snapshot for the reactive SwiftUI visualizer.
public struct AudioVisualSnapshot: Sendable, Equatable {
    public let bandLevels: BandLevels
    public let rms: Float

    public var bands: [Float] { bandLevels.array }

    @inline(__always)
    public func band(_ index: Int) -> Float {
        bandLevels[index]
    }

    public init(bandLevels: BandLevels = BandLevels(), rms: Float = 0) {
        self.bandLevels = bandLevels
        self.rms = rms
    }

    public init(bands: [Float], rms: Float = 0) {
        self.bandLevels = BandLevels(array: bands)
        self.rms = rms
    }
}

/// Lightweight 8-band envelope follower updated on the audio thread and read on the UI thread.
/// Completely free of heap allocations and deallocations in `processBlock`.
final class BandAnalyser: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: AudioVisualSnapshot())
    private var envelopes = InlineArray<8, Float>(repeating: 0)
    private var lpStates = InlineArray<8, Float>(repeating: 0)
    private let cutoffs: InlineArray<8, Float> = [80, 160, 320, 640, 1200, 2400, 4800, 9600]
    private var coeffs = InlineArray<8, Float>(repeating: 0.1)

    init(sampleRate: Float) {
        for i in 0..<8 {
            let hz = min(cutoffs[i], sampleRate * 0.45)
            coeffs[i] = 1.0 - exp(-2.0 * .pi * hz / sampleRate)
        }
    }

    func processBlock(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }
        var sumSq: Float = 0
        var prevLP: Float = 0

        for frame in 0..<count {
            let mono = 0.5 * (left[frame] + right[frame])
            sumSq += mono * mono
            prevLP = 0
            for b in 0..<8 {
                lpStates[b] += coeffs[b] * (mono - lpStates[b])
                let bandSample = lpStates[b] - prevLP
                prevLP = lpStates[b]
                let absVal = abs(bandSample)
                envelopes[b] = envelopes[b] * 0.9992 + absVal * 0.0008
            }
        }

        let rms = sqrt(sumSq / Float(count))
        let levels = BandLevels(
            min(max(envelopes[0] * 4.5, 0), 1),
            min(max(envelopes[1] * 4.5, 0), 1),
            min(max(envelopes[2] * 4.5, 0), 1),
            min(max(envelopes[3] * 4.5, 0), 1),
            min(max(envelopes[4] * 4.5, 0), 1),
            min(max(envelopes[5] * 4.5, 0), 1),
            min(max(envelopes[6] * 4.5, 0), 1),
            min(max(envelopes[7] * 4.5, 0), 1)
        )
        let snapshot = AudioVisualSnapshot(
            bandLevels: levels,
            rms: min(max(rms * 2.8, 0), 1)
        )
        lock.withLockIfAvailable { state in
            state = snapshot
        }
    }

    func read() -> AudioVisualSnapshot {
        lock.withLock { $0 }
    }
}
