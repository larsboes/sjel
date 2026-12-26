import AVKit
import SwiftUI

struct VideoTimeline {
    enum Side: String, CaseIterable { case left = "Left", right = "Right" }
    let duration: Double

    init?(left: Double, right: Double) {
        guard left.isFinite, right.isFinite, min(left, right) > 0 else { return nil }
        duration = min(left, right)
    }

    func position(_ seconds: Double) -> Double {
        seconds.isFinite ? min(duration, max(0, seconds)) : 0
    }

    enum Correction: Equatable { case none, stop, align(Double) }

    func correction(left: Double, right: Double) -> Correction {
        guard left.isFinite, right.isFinite else { return .none }
        if max(left, right) >= duration { return .stop }
        return abs(left - right) > 0.08 ? .align(position(left)) : .none
    }
}

@MainActor @Observable final class ComparisonPlayback {
    let left: AVPlayer
    let right: AVPlayer
    private(set) var timeline: VideoTimeline?
    private(set) var position = 0.0
    private(set) var playing = false
    private(set) var failed = false
    private var resumeAfterScrub = false
    private var scheduledStart: CMTime?
    var audible = VideoTimeline.Side.left {
        didSet { applySound() }
    }

    init(left: AVPlayer, right: AVPlayer) {
        self.left = left
        self.right = right
        applySound()
        for player in [left, right] {
            player.automaticallyWaitsToMinimizeStalling = false
        }
    }

    private func applySound() {
        let silent = audible == .left ? right : left
        let active = audible == .left ? left : right
        silent.isMuted = true
        active.isMuted = false
    }

    func pause() {
        playing = false
        resumeAfterScrub = false
        scheduledStart = nil
        left.pause()
        right.pause()
    }

    func play() {
        guard let timeline, !failed else { return }
        start(at: position >= timeline.duration ? 0 : position)
    }

    private func start(at seconds: Double) {
        // Both timebases use the same host clock, including after a scrub or drift correction.
        let start = CMClockGetTime(CMClockGetHostTimeClock()) + CMTime(seconds: 0.12, preferredTimescale: 600)
        scheduledStart = start
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        for player in [left, right] {
            player.currentItem?.cancelPendingSeeks()
            player.setRate(1, time: time, atHostTime: start)
        }
        playing = true
    }

    func scrub(_ seconds: Double) {
        guard let timeline else { return }
        position = timeline.position(seconds)
        let time = CMTime(seconds: position, preferredTimescale: 600)
        for player in [left, right] {
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func editing(_ active: Bool) {
        if active {
            let wasPlaying = playing
            pause()
            resumeAfterScrub = wasPlaying
        } else if resumeAfterScrub {
            resumeAfterScrub = false
            play()
        }
    }

    func tick() {
        guard let a = left.currentItem, let b = right.currentItem else { return }
        if a.status == .failed || b.status == .failed {
            pause()
            failed = true
            return
        }
        guard a.status == .readyToPlay, b.status == .readyToPlay else { return }
        if timeline == nil {
            timeline = VideoTimeline(left: a.duration.seconds, right: b.duration.seconds)
        }
        guard let timeline, playing else { return }
        if let scheduledStart, CMClockGetTime(CMClockGetHostTimeClock()) < scheduledStart { return }
        let first = left.currentTime().seconds
        position = timeline.position(first)
        switch timeline.correction(left: first, right: right.currentTime().seconds) {
        case .none: break
        case .stop:
            pause()
            scrub(timeline.duration)
        case .align(let time):
            start(at: time)
        }
    }
}

struct ComparisonTransport: View {
    @Bindable var playback: ComparisonPlayback

    var body: some View {
        if playback.failed {
            Text("Paired playback unavailable")
        } else if let timeline = playback.timeline {
            HStack {
                Button(playback.playing ? "Pause" : "Play", systemImage: playback.playing ? "pause.fill" : "play.fill") {
                    if playback.playing { playback.pause() } else { playback.play() }
                }
                Slider(value: Binding(get: { playback.position }, set: playback.scrub),
                       in: 0...timeline.duration, onEditingChanged: playback.editing)
                    .accessibilityLabel("Both videos")
                Text("\(playback.position, specifier: "%.2f") / \(timeline.duration, specifier: "%.2f") s")
                    .font(.caption.monospacedDigit())
                Picker("Sound", selection: $playback.audible) {
                    ForEach(VideoTimeline.Side.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented).fixedSize()
            }
        } else {
            ProgressView("Preparing both videos…")
        }
    }
}

struct ComparisonVideo: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
