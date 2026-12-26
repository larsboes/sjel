import Foundation
@testable import SoundscapeKit

/// The suite name for test UserDefaults: an absolute path in the temporary folder. CFPreferences
/// stores an absolute-path suite in that file, so tests leave no plist in `~/Library/Preferences`.
/// `removePersistentDomain` alone still leaves an empty plist there.
func testSuite(_ name: String) -> String {
    FileManager.default.temporaryDirectory.appending(path: "\(name).defaults").path
}

extension SoundscapePlayer {
    /// A player whose stores live in a fresh temporary folder. `SoundscapePlayer.isolated()` would write
    /// the owner's real presets, listening profile, widget state and UserDefaults.
    @MainActor
    static func isolated(defaults: UserDefaults? = nil) -> SoundscapePlayer {
        let folder = FileManager.default.temporaryDirectory.appending(path: "soundscape-test-\(UUID())")
        return SoundscapePlayer(presetStore: SoundscapePresetStore(fileURL: folder.appending(path: "presets.json")),
                                sharedStore: SoundscapeSharedStore(fileURL: folder.appending(path: "shared.json")),
                                profileStore: PersonalSoundscapeProfileStore(fileURL: folder.appending(path: "profile.json")),
                                defaults: defaults ?? UserDefaults(suiteName: testSuite("soundscape-test-\(UUID())"))!)
    }
}

extension SleepCycleController {
    /// A controller with its own night log and UserDefaults, for the same reason as `SoundscapePlayer.isolated()`.
    @MainActor
    static func isolated() -> SleepCycleController {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sleep-test-\(UUID())")
        return SleepCycleController(logStore: NightLogStore(fileURL: folder.appending(path: "nights.json")),
                                    defaults: UserDefaults(suiteName: testSuite("sleep-test-\(UUID())"))!)
    }
}
