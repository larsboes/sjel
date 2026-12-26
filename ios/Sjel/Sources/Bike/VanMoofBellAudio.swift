import AVFoundation
import Foundation
import Observation

extension VanMoofBellClip {
    static func prepare(url: URL) throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        guard (1...8).contains(source.channelCount), (1_000...384_000).contains(source.sampleRate) else {
            throw VanMoofError.audio
        }
        let frames = file.length
        guard frames > 0, Double(frames) <= Double(maxSeconds) * source.sampleRate else { throw VanMoofError.clipLength }
        guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(frames)),
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate), channels: 1, interleaved: true),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: sampleRate * UInt32(maxSeconds)),
              let converter = AVAudioConverter(from: source, to: format) else { throw VanMoofError.audio }
        try file.read(into: input)

        // Conversion (including channel mixing and resampling) stays entirely on the phone.
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            guard !consumed else { state.pointee = .endOfStream; return nil }
            consumed = true
            state.pointee = .haveData
            return input
        }
        guard status != .error, let samples = output.int16ChannelData?.pointee, output.frameLength > 0 else {
            throw error ?? VanMoofError.audio as NSError
        }
        return try Self(pcm: Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.size))
    }
}

@MainActor @Observable
final class VanMoofBellAudio {
    private(set) var clip: VanMoofBellClip?
    private(set) var title: String?
    private(set) var recording = false
    private(set) var busy = false
    private(set) var message: String?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var sessionConfig: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    @ObservationIgnored private var operation: Task<Void, Never>?

    func choose(_ url: URL) {
        guard !busy, !recording else { return }
        message = nil
        player?.stop()
        clip = nil
        title = nil
        busy = true
        operation = Task {
            await prepare(url, title: url.deletingPathExtension().lastPathComponent)
            if !Task.isCancelled { busy = false }
        }
    }

    func preview() {
        guard let clip else { return }
        message = nil
        player?.stop()
        do {
            let player = try AVAudioPlayer(data: clip.wave)
            guard player.play() else { throw VanMoofError.audio }
            self.player = player
        } catch {
            message = error.localizedDescription
        }
    }

    func startRecording() {
        guard !busy, !recording else { return }
        message = nil
        player?.stop()
        busy = true
        operation = Task { [weak self] in
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard let self, !Task.isCancelled else { return }
            busy = false
            guard allowed else { message = "Allow microphone access for Sjel in Settings to record a bell."; return }
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appendingPathExtension("wav")
            do {
                let session = AVAudioSession.sharedInstance()
                sessionConfig = (session.category, session.mode, session.categoryOptions)
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
                try session.setActive(true)
                let recorder = try AVAudioRecorder(url: url, settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: VanMoofBellClip.sampleRate,
                    AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
                ])
                guard recorder.record(forDuration: Double(VanMoofBellClip.maxSeconds)) else { throw VanMoofError.audio }
                clip = nil
                title = nil
                self.recorder = recorder
                recording = true
                try await Task.sleep(for: .seconds(VanMoofBellClip.maxSeconds))
                stopRecording()
            } catch is CancellationError {
                // The view or Stop has already cleaned up the recording session.
            } catch {
                restoreSession()
                try? FileManager.default.removeItem(at: url)
                message = error.localizedDescription
            }
        }
    }

    func stopRecording() {
        guard let recorder else { return }
        operation?.cancel()
        recorder.stop()
        self.recorder = nil
        recording = false
        restoreSession()
        busy = true
        let url = recorder.url
        operation = Task {
            defer { try? FileManager.default.removeItem(at: url) }
            await prepare(url, title: "Recording")
            if !Task.isCancelled { busy = false }
        }
    }

    func stop() {
        operation?.cancel()
        operation = nil
        player?.stop()
        player = nil
        if let recorder {
            recorder.stop()
            try? FileManager.default.removeItem(at: recorder.url)
            self.recorder = nil
        }
        restoreSession()
        recording = false
        busy = false
    }

    private func prepare(_ url: URL, title: String) async {
        do {
            let prepared = try await Task.detached { try VanMoofBellClip.prepare(url: url) }.value
            try Task.checkCancellation()
            clip = prepared
            self.title = title
        } catch {
            if !Task.isCancelled { message = (error as? VanMoofError)?.localizedDescription ?? VanMoofError.audio.localizedDescription }
        }
    }

    private func restoreSession() {
        guard let (category, mode, options) = sessionConfig else { return }
        sessionConfig = nil
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(category, mode: mode, options: options)
    }
}
