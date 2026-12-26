import Foundation
import LearningKit
import Testing
@testable import Sjel

/// A file that exists but cannot be read is not an empty one. A new entry never replaces it.
@MainActor
@Suite struct UnreadableFileTests {
    private func folder() throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "unreadable-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aNewLayoutKeepsLayoutsThatCannotBeRead() throws {
        let scan = try folder(), file = RoomLayoutStore.fileURL(in: scan)
        defer { try? FileManager.default.removeItem(at: scan) }
        let first = try RoomLayoutStore.add("Desk", pieces: [], in: scan)
        #expect(first.map(\.name) == ["Desk"])
        #expect(try RoomLayoutStore.add("desk", pieces: [], in: scan).map(\.name) == ["desk"], "The same name is replaced")

        let bytes = Data(#"[{"name":"Of a newer version"}]"#.utf8)
        try bytes.write(to: file)
        #expect(throws: (any Error).self) { try RoomLayoutStore.add("Window", pieces: [], in: scan) }
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func aCardKeepsANoteThatCannotBeRead() throws {
        let root = try folder(), note = root.appending(path: "Resources/Vocab.md")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        let store = MacLearningStore(sharedStore: MacLearningSharedStore(fileURL: root.appending(path: "state.json")))
        let bytes = Data("# Vocab\n\n- **Sonder** — a vivid life\n".utf8) + [0xFF]
        try bytes.write(to: note)
        store.addCard(kind: .vocab, title: "Saudade", snippet: "longing", vaultRoot: root)
        #expect(try Data(contentsOf: note) == bytes)
        #expect(store.lastError != nil)

        try Data("# Vocab\n".utf8).write(to: note)
        store.addCard(kind: .vocab, title: "Saudade", snippet: "longing", vaultRoot: root)
        #expect(try String(contentsOf: note, encoding: .utf8) == "# Vocab\n\n- **Saudade** — longing\n")
        #expect(store.lastError == nil)
    }
}
