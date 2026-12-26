import Foundation
import LearningKit
import Testing
@testable import Sjel

@MainActor
@Suite struct LearningSyncTests {
    /// Holds the progress file as a slow iCloud would.
    @Test func aFavoriteDoesNotWaitForTheVault() async throws {
        let folder = URL.temporaryDirectory.appending(path: "learning-sync-\(UUID())"), root = folder.appending(path: "Vault")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let shared = MacLearningSharedStore(fileURL: folder.appending(path: "State/state.json"))
        let store = MacLearningStore(sharedStore: shared), card = store.cards[0]
        store.sync(vaultRoot: root)

        // `LearningStateFile` locks the folder of the file.
        let lock = open(root.path, O_RDONLY | O_DIRECTORY)
        #expect(flock(lock, LOCK_EX) == 0)
        let started = ContinuousClock.now
        store.toggleFavorite(card)
        #expect(ContinuousClock.now - started < .milliseconds(300))
        #expect(store.favoriteIDs == [card.id])
        #expect(shared.load().pendingProgress.count == 1, "The vault does not have it yet")

        close(lock)
        await store.progressTask?.value
        #expect(shared.load().pendingProgress.isEmpty)
        let saved = try LearningStateFile.read(LearningProgressSnapshot.self, at: root.appending(path: LearningProgressSnapshot.fileName))
        #expect(saved?.favoriteIDs == [card.id])
        #expect(store.favoriteIDs == [card.id])
    }
}
