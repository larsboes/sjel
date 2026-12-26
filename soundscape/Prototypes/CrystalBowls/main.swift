import AVFoundation
import Foundation

// Listening prototype only. Compile together with SoundscapeKit/Audio/DSPPrimitives.swift.
private let clipSeconds = 120.0
private let slotCount = 2
private let seed: UInt32 = 0xB0A1_5010
private let pitches = [196.0, 220.0, 246.94, 293.66] // G3, A3, B3, D4
private let roomSize: Float = 0.72

private struct Strike {
    var start: Double
    var frequency: Double
    var attack: Double
    var decay: Double
    var pan: Float
    var level: Float
}

private func score(singleStrike: Bool) -> [Strike] {
    var rng = XorShift32(seed: seed)
    var strikes: [Strike] = []
    var start = 0.7
    var previousPitch = 0
    while start < clipSeconds - 14 {
        let shift = 1 + Int(rng.nextUInt32() % UInt32(pitches.count - 1))
        let index = (previousPitch + shift) % pitches.count
        strikes.append(Strike(start: start, frequency: pitches[index],
                              attack: 0.075 + Double(rng.nextUnit()) * 0.070,
                              decay: 2.9 + Double(rng.nextUnit()) * 1.3,
                              pan: 0.31 + rng.nextUnit() * 0.38, level: 0.08 + rng.nextUnit() * 0.025))
        if singleStrike { break }
        previousPitch = index
        start += 6.1 + Double(rng.nextUnit()) * 6.0
    }
    return strikes
}

private struct BowlVoice {
    var phase = 0.0
    var step: Double
    var attackFrames: Int
    var age = 0
    var envelope: Float
    var decay: Float
    var left: Float
    var right: Float

    init(_ strike: Strike, sampleRate: Double) {
        step = strike.frequency / sampleRate
        attackFrames = Int(strike.attack * sampleRate)
        envelope = strike.level
        decay = Float(exp(-1.0 / (strike.decay * sampleRate)))
        left = cos(strike.pan * .pi / 2)
        right = sin(strike.pan * .pi / 2)
    }

    mutating func next() -> (Float, Float) {
        let a = min(1, Float(age) / Float(attackFrames))
        let attack = a * a * (3 - 2 * a)
        let tone = Float(sin(phase * 2 * .pi)) * attack * envelope
        envelope *= decay
        age += 1
        phase += step
        if phase >= 1 { phase -= 1 }
        return (tone * left, tone * right)
    }
}

private struct Voice {
    var bowl: BowlVoice?
    var pulse = PulseVoice()
    var releaseAt = Int.max

    mutating func strike(_ note: Strike, sampleRate: Double, usePulse: Bool, releaseAt: Int) {
        self.releaseAt = releaseAt
        if usePulse {
            // Match the fundamental's decay time. PulseVoice still has its stock attack and partials.
            pulse.trigger(frequency: note.frequency, level: note.level, pan: note.pan,
                          decaySeconds: Float(note.decay * 4.5), sampleRate: Float(sampleRate))
        } else {
            bowl = BowlVoice(note, sampleRate: sampleRate)
        }
    }

    mutating func next(frame: Int, sampleRate: Double, usePulse: Bool, releaseLength: Int) -> (Float, Float) {
        let pair = usePulse ? pulse.nextStereo(sampleRate: sampleRate, brightness: 0.22) : (bowl?.next() ?? (0, 0))
        // Clear only the quiet end of a tail before this slot plays another strike.
        let fade = min(1, Float(releaseAt - frame) / Float(releaseLength))
        let gain = fade * fade * (3 - 2 * fade)
        return (pair.0 * gain, pair.1 * gain)
    }
}

private func render(_ url: URL, sampleRate: Double, usePulse: Bool = false, singleStrike: Bool = false) throws {
    let notes = score(singleStrike: singleStrike)
    let frames = notes.map { Int($0.start * sampleRate) }
    let totalFrames = Int((singleStrike ? 32.0 : clipSeconds) * sampleRate)
    let releaseLength = Int(1.0 * sampleRate)
    let exitLength = Int(3.0 * sampleRate)
    let block = 1024
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate,
                                  AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true]
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(block))!
    let channels = buffer.floatChannelData!
    var voices = Array(repeating: Voice(), count: slotCount)
    var space = StereoSpaceFX(sampleRate: Float(sampleRate))
    var nextNote = 0

    for start in stride(from: 0, to: totalFrames, by: block) {
        let count = min(block, totalFrames - start)
        buffer.frameLength = AVAudioFrameCount(count)
        for i in 0..<count {
            let frame = start + i
            if nextNote < frames.count, frame == frames[nextNote] {
                let reuse = nextNote + slotCount
                let releaseAt = reuse < frames.count ? frames[reuse] : totalFrames
                voices[nextNote % slotCount].strike(notes[nextNote], sampleRate: sampleRate,
                                                      usePulse: usePulse, releaseAt: releaseAt)
                nextNote += 1
            }
            var left: Float = 0
            var right: Float = 0
            for slot in voices.indices {
                let (l, r) = voices[slot].next(frame: frame, sampleRate: sampleRate, usePulse: usePulse, releaseLength: releaseLength)
                left += l
                right += r
            }
            let (l, r) = space.process(left: left, right: right, space: roomSize)
            let fade = min(1, Float(totalFrames - 1 - frame) / Float(exitLength))
            channels[0][i] = l * fade
            channels[1][i] = r * fade
        }
        try file.write(from: buffer)
    }
    precondition(nextNote == notes.count)
    print("\(url.lastPathComponent): rendered strikes=\(nextNote), sample rate=\(Int(sampleRate)) Hz")
}

let arguments = CommandLine.arguments.dropFirst()
guard arguments.count == 2, let path = arguments.first, let rateText = arguments.last,
      let rate = Double(rateText), [44_100, 48_000].contains(rate) else {
    fputs("Usage: crystal-bowls OUTPUT_DIR {44100|48000}\n", stderr)
    exit(2)
}
let output = URL(fileURLWithPath: path, isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
try render(output.appendingPathComponent("Crystal-Bowls.wav"), sampleRate: rate)
try render(output.appendingPathComponent("PulseVoice-baseline.wav"), sampleRate: rate, usePulse: true)
try render(output.appendingPathComponent("Isolated-strike.wav"), sampleRate: rate, singleStrike: true)
