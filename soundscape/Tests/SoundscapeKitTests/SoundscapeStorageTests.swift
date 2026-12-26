import Foundation
import XCTest
@testable import SoundscapeKit

final class SoundscapeStorageTests: XCTestCase {
    func testLegacyFilesMoveOnceAndNeverReplaceACurrentCopy() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }
        let legacy = root.appending(path: "Smiverk/Soundscape", directoryHint: .isDirectory)
        let current = root.appending(path: "Sjel/Soundscape", directoryHint: .isDirectory)

        // Fresh install: no legacy folder, nothing to move.
        XCTAssertEqual(SoundscapeStorage.directory(applicationSupport: root), current)
        XCTAssertFalse(fm.fileExists(atPath: legacy.path))

        func write(_ text: String, _ url: URL) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

        try write("legacy-only", legacy.appending(path: "presets.json"))
        try write("same", legacy.appending(path: "nights.json"))
        try write("same", current.appending(path: "nights.json"))
        try write("legacy-differs", legacy.appending(path: "personal-profile.json"))
        try write("current", current.appending(path: "personal-profile.json"))

        let moved = SoundscapeStorage.migrateLegacyFiles(from: legacy, to: current)

        XCTAssertEqual(moved, ["presets.json"])
        XCTAssertEqual(try read(current.appending(path: "presets.json")), "legacy-only")
        XCTAssertFalse(fm.fileExists(atPath: legacy.appending(path: "nights.json").path),
                       "An identical legacy copy is dropped")
        XCTAssertEqual(try read(current.appending(path: "personal-profile.json")), "current",
                       "A current file is never overwritten")
        XCTAssertEqual(try read(legacy.appending(path: "personal-profile.json")), "legacy-differs",
                       "A differing legacy copy stays for review")

        // Once the conflict is resolved, the legacy folder and its empty parent go away.
        try fm.removeItem(at: legacy.appending(path: "personal-profile.json"))
        XCTAssertEqual(SoundscapeStorage.migrateLegacyFiles(from: legacy, to: current), [])
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "Smiverk").path))
    }
}
