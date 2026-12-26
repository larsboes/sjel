import XCTest
@testable import SoundscapeKit

/// A file that exists but cannot be read is not an empty one. Its bytes stay, and the other device keeps its copy.
@MainActor
final class UnreadableFileTests: XCTestCase {
    /// One device: its own folder for local files, and a sync folder that it shares with the other one.
    @MainActor
    private final class Device {
        let local: URL
        private let shared: URL
        private let defaults = UserDefaults(suiteName: testSuite("unreadable-\(UUID())"))!
        private(set) var player: SoundscapePlayer!
        private(set) var night: SleepCycleController!
        private(set) var sync: SjelSync!

        init(root: URL, name: String) {
            local = root.appending(path: name)
            shared = root.appending(path: "shared")
            launch()
        }

        /// Starts the app again on the same files.
        func launch() {
            let player = SoundscapePlayer(presetStore: .init(fileURL: file("presets.json")), sharedStore: .init(fileURL: file("shared.json")),
                                          profileStore: .init(fileURL: file("profile.json")), defaults: defaults)
            let night = SleepCycleController(logStore: .init(fileURL: file("nights.json")), defaults: defaults), shared = shared
            (self.player, self.night) = (player, night)
            sync = SjelSync(transport: SyncFolderTransport(root: { shared }), domains: SoundscapeSyncDomains.all(player: player, night: night),
                            defaults: defaults, live: { nil })
        }

        func file(_ name: String) -> URL { local.appending(path: name) }

        /// Changes one text in a saved file, as a newer version of the app would.
        func replace(_ old: String, with new: String, in name: String) throws -> Data {
            let text = try String(contentsOf: file(name), encoding: .utf8)
            XCTAssertTrue(text.contains(old), "\(name) has no \(old)")
            try text.replacingOccurrences(of: old, with: new).write(to: file(name), atomically: true, encoding: .utf8)
            return try Data(contentsOf: file(name))
        }

        func files(_ prefix: String) throws -> [Data] {
            try FileManager.default.contentsOfDirectory(at: local, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(prefix) }.map { try Data(contentsOf: $0) }
        }
    }

    private var root: URL!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws { root = .temporaryDirectory.appending(path: "unreadable-\(UUID())") }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func devices() -> (Device, Device) { (Device(root: root, name: "mac"), Device(root: root, name: "phone")) }

    /// Several rounds, each later than the last one, so a wrong "newest change" would win.
    private func syncBoth(_ a: Device, _ b: Device, from second: Double) {
        for round in 0..<3 {
            a.sync.sync(now: start.addingTimeInterval(second + Double(round) * 10))
            b.sync.sync(now: start.addingTimeInterval(second + Double(round) * 10 + 5))
        }
    }

    func testAnUnknownModeInOnePresetKeepsThePresetsOfBothDevices() throws {
        let (mac, phone) = devices()
        mac.player.mode = .focus
        mac.player.saveCurrentPreset(name: "Deep work")
        mac.player.saveCurrentPreset(name: "Reading")
        syncBoth(mac, phone, from: 0)
        XCTAssertEqual(phone.player.customPresets.count, 2)

        let bytes = try mac.replace("\"focus\"", with: "\"mode-of-a-newer-version\"", in: "presets.json")
        // The second launch is not better informed than the first one.
        for launch in 1...2 {
            mac.launch()
            syncBoth(mac, phone, from: Double(launch) * 100)
            XCTAssertEqual(phone.player.customPresets.map(\.name), ["Reading", "Deep work"], "launch \(launch)")
        }
        mac.player.saveCurrentPreset(name: "New")
        XCTAssertNotNil(mac.player.presetsProblem, "The owner must see that the mix was not saved")
        mac.launch()
        syncBoth(mac, phone, from: 300)
        XCTAssertEqual(phone.player.customPresets.map(\.name), ["Reading", "Deep work"])
        XCTAssertEqual(try Data(contentsOf: mac.file("presets.json")), bytes)
    }

    func testPresetsThatCanBeReadAgainAreKept() throws {
        let mac = Device(root: root, name: "mac")
        mac.player.saveCurrentPreset(name: "Old")
        let file = mac.file("presets.json").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        mac.launch()
        XCTAssertTrue(mac.player.customPresets.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        mac.player.saveCurrentPreset(name: "New")
        mac.launch()
        XCTAssertEqual(mac.player.customPresets.map(\.name), ["New", "Old"])
    }

    func testAnUnreadableProfileKeepsItsBytesAndTheOtherDevice() throws {
        let (mac, phone) = devices()
        mac.player.setAutoPersonalize(false)
        syncBoth(mac, phone, from: 0)
        XCTAssertFalse(phone.player.personalProfile.autoPersonalize)

        let bytes = try mac.replace("false", with: "\"broken\"", in: "profile.json")
        mac.launch()
        syncBoth(mac, phone, from: 100)
        mac.player.saveSculptedPreference()
        syncBoth(mac, phone, from: 200)
        XCTAssertFalse(phone.player.personalProfile.autoPersonalize)
        XCTAssertEqual(try Data(contentsOf: mac.file("profile.json")), bytes)
    }

    func testANewNightIsSavedBesideAnUnreadableHistory() throws {
        let (mac, phone) = devices()
        func sleep(_ device: Device, day: Double) {
            let bed = start.addingTimeInterval(day * 86400)
            device.night.startNight(player: device.player, now: bed)
            device.night.stop(player: device.player, now: bed.addingTimeInterval(8 * 3600))
        }
        sleep(mac, day: 0)
        syncBoth(mac, phone, from: 90_000)
        XCTAssertEqual(phone.night.history.count, 1)

        let bytes = try mac.replace("\"warmRain\"", with: "\"sound-of-a-newer-version\"", in: "nights.json")
        mac.launch()
        syncBoth(mac, phone, from: 91_000)
        XCTAssertEqual(try Data(contentsOf: mac.file("nights.json")), bytes, "Reading and syncing change nothing")
        XCTAssertEqual(phone.night.history.count, 1)

        sleep(mac, day: 2)
        XCTAssertTrue(try mac.files("nights").contains(bytes), "The old history must stay in a file")
        mac.launch()
        XCTAssertEqual(mac.night.history.count, 1, "The new night is saved")
        syncBoth(mac, phone, from: 300_000)
        XCTAssertEqual([mac.night.history.count, phone.night.history.count], [2, 2], "The synced night comes back")
    }
}
