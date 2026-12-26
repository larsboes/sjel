import AVFoundation
import Foundation
import Speech

enum QuickNoteTranscription {
    enum Language: String, CaseIterable, Identifiable {
        case device, english, german

        var id: Self { self }

        var title: String {
            switch self {
            case .device: "Device language"
            case .english: "English"
            case .german: "German"
            }
        }

        var locale: Locale {
            switch self {
            case .device: Locale(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
            case .english: Locale(identifier: "en-US")
            case .german: Locale(identifier: "de-DE")
            }
        }
    }

    enum Failure: LocalizedError {
        case unavailable, unsupportedLanguage, missingModel, empty

        var errorDescription: String? {
            switch self {
            case .unavailable: "On-device transcription is unavailable on this device. You can still type the note."
            case .unsupportedLanguage: "This language isn’t supported for offline dictation. Choose another language or type the note."
            case .missingModel: "The on-device language model isn’t ready. Connect to the internet to download it and try again."
            case .empty: "No speech was transcribed. Try another recording or type the note."
            }
        }
    }

    static func prepare(_ locale: Locale) async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable else { throw Failure.unavailable }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw Failure.unsupportedLanguage
        }
        let transcriber = SpeechTranscriber(locale: supported, preset: .transcription)
        let modules = [transcriber]
        if await AssetInventory.status(forModules: modules) != .installed {
            if let installation = try await AssetInventory.assetInstallationRequest(supporting: modules) {
                try await installation.downloadAndInstall()
            }
            guard await AssetInventory.status(forModules: modules) == .installed else { throw Failure.missingModel }
        }
        return transcriber
    }

    static func transcribe(_ url: URL, using transcriber: SpeechTranscriber) async throws -> String {
        let file = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let transcript = try await withTaskCancellationHandler {
            async let text = finalText(from: transcriber)
            do {
                try Task.checkCancellation()
                if let end = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                return try await text
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
        guard !transcript.isEmpty else { throw Failure.empty }
        return transcript
    }

    private static func finalText(from transcriber: SpeechTranscriber) async throws -> String {
        var text = ""
        // The module's final segments include their spacing; do not rebuild or rewrite them.
        for try await segment in transcriber.results where segment.isFinal {
            text += String(segment.text.characters)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
