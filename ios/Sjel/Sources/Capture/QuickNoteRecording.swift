import AVFoundation
import Observation
import Speech

@MainActor @Observable
final class QuickNoteRecording {
    enum Phase {
        case idle, preparing, recording, transcribing

        var status: String? {
            switch self {
            case .idle: nil
            case .preparing: "Preparing on-device speech. The language model may need a one-time download."
            case .recording: "Recording on this iPhone…"
            case .transcribing: "Transcribing on this iPhone…"
            }
        }
    }

    private(set) var phase: Phase = .idle
    private(set) var errorMessage: String?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var transcriber: SpeechTranscriber?
    @ObservationIgnored private var sessionConfig: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    func start(language: QuickNoteTranscription.Language) {
        guard phase == .idle else { return }
        errorMessage = nil
        phase = .preparing
        operation = Task { [weak self] in
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled, let self else { return }
            guard allowed else {
                fail("Allow microphone access for Sjel in Settings to dictate a note.")
                return
            }
            do {
                let transcriber = try await QuickNoteTranscription.prepare(language.locale)
                try Task.checkCancellation()
                try beginRecording(using: transcriber)
                phase = .recording
                operation = nil
            } catch {
                if !Task.isCancelled { fail(error.localizedDescription) }
            }
        }
    }

    func finish(onText: @escaping @MainActor (String) -> Void) {
        guard phase == .recording, let recorder, let transcriber else { return }
        let url = recorder.url
        stopMicrophone()
        phase = .transcribing
        operation = Task { [weak self] in
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let text = try await QuickNoteTranscription.transcribe(url, using: transcriber)
                try Task.checkCancellation()
                guard let self else { return }
                onText(text)
                phase = .idle
                operation = nil
            } catch {
                if !Task.isCancelled { self?.fail(error.localizedDescription) }
            }
        }
    }

    func cancel() {
        operation?.cancel()
        operation = nil
        let url = recorder?.url
        stopMicrophone()
        if let url { try? FileManager.default.removeItem(at: url) }
        phase = .idle
    }

    private func beginRecording(using transcriber: SpeechTranscriber) throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".caf")
        let session = AVAudioSession.sharedInstance()
        sessionConfig = (session.category, session.mode, session.categoryOptions)
        do {
            try session.setCategory(.record, mode: .measurement)
            try session.setActive(true)
            let recorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
            ])
            guard recorder.record() else { throw CocoaError(.fileWriteUnknown) }
            self.recorder = recorder
            self.transcriber = transcriber
        } catch {
            stopMicrophone()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private func stopMicrophone() {
        recorder?.stop()
        recorder = nil
        transcriber = nil
        guard let (category, mode, options) = sessionConfig else { return }
        sessionConfig = nil
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(category, mode: mode, options: options)
    }

    private func fail(_ message: String) {
        errorMessage = message
        phase = .idle
        operation = nil
    }
}
