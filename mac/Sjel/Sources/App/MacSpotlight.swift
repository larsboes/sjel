import CoreSpotlight
import Foundation
import LearningKit
import UniformTypeIdentifiers

/// Indexes vault learning cards into macOS CoreSpotlight, skipping unchanged snapshots.
enum MacSpotlight {
    private static let learningDomain = "io.github.larsboes.sjel.mac.learning"
    @MainActor private static var lastIndexedDigest: [String] = []

    @MainActor
    static func indexLearningCards(_ cards: [LearningCard]) {
        let slice = Array(cards.prefix(150))
        let digest = slice.map { "\($0.id)|\($0.title)|\($0.snippet)" }
        guard digest != lastIndexedDigest else { return }
        lastIndexedDigest = digest

        Task.detached(priority: .utility) {
            let items = slice.map { card -> CSSearchableItem in
                let attrs = CSSearchableItemAttributeSet(contentType: .text)
                attrs.title = card.title
                attrs.contentDescription = card.snippet
                attrs.keywords = [card.kind.rawValue, card.tag].compactMap { $0 }
                return CSSearchableItem(
                    uniqueIdentifier: "mac-learning:\(card.id)",
                    domainIdentifier: learningDomain,
                    attributeSet: attrs
                )
            }
            let index = CSSearchableIndex.default()
            try? await index.deleteSearchableItems(withDomainIdentifiers: [learningDomain])
            guard !items.isEmpty else { return }
            try? await index.indexSearchableItems(items)
        }
    }
}
