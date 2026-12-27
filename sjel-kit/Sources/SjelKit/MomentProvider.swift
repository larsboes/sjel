import Foundation

/// One pluggable source of Today moments. Built-in rules, custom Swift features, and validated
/// JSON cards (`CardSpecMomentProvider`) all conform to this single contract.
public protocol MomentProvider: Sendable {
    var id: String { get }
    func moments(in context: MomentContext, preferences: SjelPreferences) -> [Moment]
}

/// Adapts a `CardSpecStore` snapshot into Today moments without changing any layout code.
public struct CardSpecMomentProvider: MomentProvider {
    public let id = "cards"
    public let cards: [CardSpec]

    public init(cards: [CardSpec]) {
        self.cards = cards
    }

    public func moments(in context: MomentContext, preferences: SjelPreferences) -> [Moment] {
        cards.filter { !$0.isResolved && !$0.isExpired(at: context.now) }.map { card in
            let firstRoute = card.actions.first?.route
            return Moment(
                kind: card.urgent ? .decisions : .tasks,
                prominence: card.urgent ? .lead : .card,
                title: card.title,
                detail: card.subtitle ?? card.source,
                route: card.route ?? firstRoute,
                action: card.actions.first.flatMap { action in
                    action.route.map { Moment.Action(title: action.title, route: $0) }
                },
                score: card.urgent ? 155 : card.priority
            )
        }
    }
}
