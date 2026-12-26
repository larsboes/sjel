import AVFoundation
import Foundation
import ShazamKit

/// One track that Shazam identified in a set recording.
struct IdentifiedTrack: Equatable, Sendable {
    var start: Double
    let artist: String
    let title: String
}

/// Builds a tracklist for a set recording with no published tracklist. It sends a short sample
/// every `interval` seconds to the Shazam catalog. The catalog needs the ShazamKit App Service
/// on this app's App ID (developer account → Identifiers → App Services).
enum ShazamTracklist {
    static let interval: Double = 30
    static let sampleSeconds: Double = 12
    private static let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!

    struct Sample: Equatable, Sendable {
        let at: Double
        let artist: String
        let title: String
        /// Where in the song the sample matched, in seconds.
        let offset: Double
    }

    static func identify(_ file: URL, progress: @Sendable (Double) -> Void) async throws -> [IdentifiedTrack] {
        let audio = try AVAudioFile(forReading: file)
        let rate = audio.processingFormat.sampleRate
        let duration = Double(audio.length) / rate
        var samples: [Sample] = []
        var time = 0.0
        while time + 3 < duration {
            try Task.checkCancellation()
            progress(time / duration)
            if let sample = try await match(audio, at: time) { samples.append(sample) }
            time += interval
        }
        progress(1)
        return tracklist(from: samples)
    }

    /// Joins consecutive samples of one song into one track. A track starts where the first
    /// sample places the song's beginning, but never before the previous track or the recording.
    static func tracklist(from samples: [Sample]) -> [IdentifiedTrack] {
        var tracks: [IdentifiedTrack] = []
        for sample in samples {
            if let last = tracks.last, last.artist == sample.artist, last.title == sample.title { continue }
            let earliest = (tracks.last?.start ?? -1) + 1
            tracks.append(IdentifiedTrack(start: max(sample.at - sample.offset, earliest, 0),
                                          artist: sample.artist, title: sample.title))
        }
        return tracks
    }

    /// The tracklist text that `music set --tracklist` reads.
    static func text(_ tracks: [IdentifiedTrack]) -> String {
        tracks.map { track in
            let seconds = Int(track.start.rounded(.down))
            let stamp = seconds >= 3600
                ? String(format: "%d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
                : String(format: "%d:%02d", seconds / 60, seconds % 60)
            return track.artist.isEmpty ? "\(stamp) \(track.title)" : "\(stamp) \(track.artist) - \(track.title)"
        }.joined(separator: "\n")
    }

    private static func match(_ audio: AVAudioFile, at time: Double) async throws -> Sample? {
        let rate = audio.processingFormat.sampleRate
        audio.framePosition = AVAudioFramePosition(time * rate)
        let frames = AVAudioFrameCount(sampleSeconds * rate)
        guard let source = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: frames) else { return nil }
        try audio.read(into: source, frameCount: frames)
        guard source.frameLength > 0, let mono = convert(source) else { return nil }
        let generator = SHSignatureGenerator()
        try generator.append(mono, at: nil)
        switch await SHSession().result(from: generator.signature()) {
        case .match(let found):
            guard let item = found.mediaItems.first, let title = item.title else { return nil }
            return Sample(at: time, artist: item.artist ?? "", title: title, offset: item.matchOffset)
        case .noMatch:
            return nil
        case .error(let error, _):
            throw error
        }
    }

    private static func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter = AVAudioConverter(from: buffer.format, to: format) else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 1
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            if consumed { status.pointee = .endOfStream; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return failure == nil && output.frameLength > 0 ? output : nil
    }
}
