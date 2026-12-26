import CoreSpotlight
import Foundation
import LearningKit
import UniformTypeIdentifiers

/// Indexes vault learning cards and flats into CoreSpotlight.
enum SjelSpotlight {
    static let learningDomain = "io.github.larsboes.sjel.learning"
    static let flatDomain = "io.github.larsboes.sjel.flat"

    static func indexLearningCards(_ cards: [VaultLearningCard]) {
        let items = cards.prefix(150).map { card -> CSSearchableItem in
            let attrs = CSSearchableItemAttributeSet(contentType: .text)
            attrs.title = card.title
            attrs.contentDescription = card.snippet
            attrs.keywords = [card.kind.rawValue, card.tag].compactMap { $0 }
            return CSSearchableItem(
                uniqueIdentifier: "learning:\(card.id)",
                domainIdentifier: learningDomain,
                attributeSet: attrs
            )
        }
        Task.detached(priority: .utility) {
            let index = CSSearchableIndex.default()
            try? await index.deleteSearchableItems(withDomainIdentifiers: [learningDomain])
            guard !items.isEmpty else { return }
            try? await index.indexSearchableItems(items)
        }
    }

    static func indexFlats(_ flats: [String]) {
        let items = flats.map { flat -> CSSearchableItem in
            let attrs = CSSearchableItemAttributeSet(contentType: .folder)
            attrs.title = flat
            attrs.contentDescription = "Room scan & housing flat in Sjel"
            return CSSearchableItem(
                uniqueIdentifier: "flat:\(flat)",
                domainIdentifier: flatDomain,
                attributeSet: attrs
            )
        }
        Task.detached(priority: .utility) {
            let index = CSSearchableIndex.default()
            try? await index.deleteSearchableItems(withDomainIdentifiers: [flatDomain])
            guard !items.isEmpty else { return }
            try? await index.indexSearchableItems(items)
        }
    }
}
