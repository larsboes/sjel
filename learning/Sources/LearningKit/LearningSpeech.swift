import AVFoundation
import Foundation

/// Offline text-to-speech helper for vocabulary pronunciation using `AVSpeechSynthesizer`.
@MainActor
public final class LearningSpeech {
    public static let shared = LearningSpeech()
    private let synthesizer = AVSpeechSynthesizer()

    private init() {}

    public func speak(_ text: String, tag: String? = nil) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = AVSpeechSynthesisVoice(language: Self.languageCode(for: tag))
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.92
        synthesizer.speak(utterance)
    }

    nonisolated public static func languageCode(for tag: String?) -> String {
        let lower = (tag ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return "en-US" }
        let tokens = Set(lower.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
        if !tokens.isDisjoint(with: ["spanish", "español", "espanol", "es"]) { return "es-ES" }
        if !tokens.isDisjoint(with: ["german", "deutsch", "de"]) { return "de-DE" }
        if !tokens.isDisjoint(with: ["french", "français", "francais", "fr"]) { return "fr-FR" }
        if !tokens.isDisjoint(with: ["italian", "italiano", "it"]) { return "it-IT" }
        if !tokens.isDisjoint(with: ["portuguese", "português", "portugues", "pt"]) { return "pt-PT" }
        if !tokens.isDisjoint(with: ["japanese", "nihongo", "ja", "jp"]) { return "ja-JP" }
        if !tokens.isDisjoint(with: ["dutch", "nederlands", "nl"]) { return "nl-NL" }
        return "en-US"
    }
}
