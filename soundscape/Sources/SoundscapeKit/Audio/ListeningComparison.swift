@preconcurrency import AVFoundation
import Observation

/// An explicit choice replaces one mode's preference. Auditioning never records a session.
package struct ListeningPair: Sendable {
    package let mode: SoundscapeMode
    package let variants: [SoundscapeParams]
    package let coast: CoastalMix?
    package let speaker: Bool

    package init(mode: SoundscapeMode, profile: PersonalSoundscapeProfile, mix: SoundscapeParams,
         coast: CoastalMix?, speaker: Bool, swap: Bool = .random()) {
        self.mode = mode
        self.coast = coast
        self.speaker = speaker
        let current = profile.preferredParamsByMode[mode.rawValue] ?? mode.defaultParams
        var suggestion = mix
        if suggestion == current {
            suggestion.warmth += current.warmth > 0.8 ? -0.16 : 0.16
            suggestion.brightness += current.brightness < 0.16 ? 0.14 : -0.14
            suggestion.space += current.space > 0.75 ? -0.18 : 0.18
        }
        variants = swap ? [suggestion, current] : [current, suggestion]
    }

    package struct Passage: Sendable {
        package var left: [Float]
        package var right: [Float]
        package var rms: Double
    }

    package static let rate = 24000

    /// A fresh seeded kernel for each side. Reduce only the louder side, with a single gain.
    package func render(seconds: Int = 12) throws -> [Passage] {
        let count = Self.rate * seconds
        var result = try variants.map { params in
            var state = KernelControlState(mode: mode, params: params, isPlaying: true,
                                           speakerVoicing: speaker, analysisEnabled: false)
            state.coast = coast
            let kernel = SoundscapeKernel(sampleRate: Float(Self.rate))
            kernel.updateControl(state)
            var left = [Float](repeating: 0, count: count)
            var right = left
            try left.withUnsafeMutableBufferPointer { l in
                try right.withUnsafeMutableBufferPointer { r in
                    for start in stride(from: 0, to: count, by: 1024) {
                        try Task.checkCancellation()
                        kernel.render(left: l.baseAddress! + start, right: r.baseAddress! + start,
                                      frameCount: min(1024, count - start))
                    }
                }
            }
            var sum = 0.0
            for i in 0..<count {
                let fade = min(1, Float(count - i - 1) / Float(Self.rate / 3))
                left[i] *= fade
                right[i] *= fade
                sum += Double(left[i] * left[i] + right[i] * right[i])
            }
            return Passage(left: left, right: right, rms: sqrt(sum / Double(count * 2)))
        }
        let target = min(result[0].rms, result[1].rms)
        for i in result.indices where result[i].rms > target {
            let gain = Float(target / result[i].rms)
            for j in 0..<count {
                result[i].left[j] *= gain
                result[i].right[j] *= gain
            }
            result[i].rms = target
        }
        return result
    }
}

@Observable @MainActor
package final class ListeningComparison {
    package private(set) var pair: ListeningPair?
    package private(set) var played = Set<Int>()
    package private(set) var current: Int?
    package private(set) var error: String?
    private var clips: [ListeningPair.Passage] = []
    private var engine: AVAudioEngine?
    private var render: Task<[ListeningPair.Passage], Error>?

    package init() {}

    package func prepare(_ pair: ListeningPair) async {
        close()
        self.pair = pair
        let job = Task.detached(priority: .userInitiated) { try pair.render() }
        render = job
        defer { if !job.isCancelled { render = nil } }
        if let result = try? await job.value, !job.isCancelled { clips = result }
    }

    package var ready: Bool { clips.count == 2 }

    package func play(_ index: Int, volume: Double) {
        stop()
        guard clips.indices.contains(index) else { return }
        let clip = clips[index]
        let count = AVAudioFrameCount(clip.left.count)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(ListeningPair.rate), channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let channels = buffer.floatChannelData else { return }
        buffer.frameLength = count
        channels[0].update(from: clip.left, count: Int(count))
        channels[1].update(from: clip.right, count: Int(count))
        let graph = AVAudioEngine()
        let node = AVAudioPlayerNode()
        graph.attach(node)
        do {
            try graph.connectNode(node, to: graph.mainMixerNode, format: format)
            node.volume = Float(volume)
            try graph.start()
            engine = graph
            current = index
            let id = ObjectIdentifier(graph)
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.engine.map(ObjectIdentifier.init) == id else { return }
                    self.played.insert(index)
                    self.stop()
                }
            }
            try node.playAudio(at: nil)
        } catch {
            stop()
            self.error = error.localizedDescription
        }
    }

    package func stop() {
        let graph = engine
        engine = nil
        current = nil
        graph?.stop()
    }

    package func close() {
        render?.cancel()
        render = nil
        stop()
        clips = []
        pair = nil
        played = []
        error = nil
    }
}
