import Foundation
import HealthKit

/// Mirrors Reflect mood check-ins to Apple Health's native `HKStateOfMind`.
enum StateOfMindSync {
    private static let sharedStore = HKHealthStore()

    static func save(mood: MoodLevel, emotions: [String], triggers: [String], date: Date = Date()) async {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let type = HKObjectType.stateOfMindType()
        if sharedStore.authorizationStatus(for: type) == .notDetermined {
            do {
                try await sharedStore.requestAuthorization(toShare: [type], read: [type])
            } catch {
                return
            }
        }
        guard sharedStore.authorizationStatus(for: type) == .sharingAuthorized else { return }

        let valence: Double = switch mood {
        case .terrible: -0.9
        case .bad: -0.45
        case .okay: 0.0
        case .good: 0.5
        case .awesome: 0.9
        }

        let labels: [HKStateOfMind.Label] = emotions.compactMap { mapLabel($0) }
        let associations: [HKStateOfMind.Association] = triggers.compactMap { mapAssociation($0) }

        let sample = HKStateOfMind(
            date: date,
            kind: .momentaryEmotion,
            valence: valence,
            labels: labels,
            associations: associations
        )
        try? await sharedStore.save(sample)
    }

    static func mapLabel(_ raw: String) -> HKStateOfMind.Label? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "calm": .calm
        case "balanced", "peaceful": .peaceful
        case "proud": .proud
        case "happy": .happy
        case "joyful": .joyful
        case "grateful": .grateful
        case "confident", "focused": .confident
        case "excited", "energized": .excited
        case "content": .content
        case "hopeful": .hopeful
        case "anxious", "vulnerable": .anxious
        case "worried": .worried
        case "stressed": .stressed
        case "overwhelmed": .overwhelmed
        case "confused": .indifferent
        case "sad", "down": .sad
        case "angry": .angry
        case "frustrated": .frustrated
        case "tired", "drained": .drained
        case "lonely": .lonely
        case "relieved": .relieved
        default: nil
        }
    }

    static func mapAssociation(_ raw: String) -> HKStateOfMind.Association? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "work", "study", "focus": .work
        case "family": .family
        case "friends", "social": .friends
        case "health", "sleep", "food": .health
        case "fitness", "exercise", "bike": .fitness
        case "travel", "commute", "transit": .travel
        case "weather": .weather
        case "money", "finance": .money
        case "hobbies", "music", "reading": .hobbies
        case "partner": .partner
        default: nil
        }
    }
}
