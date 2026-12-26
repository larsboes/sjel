import Foundation
import Testing
@testable import SjelKit

@Suite struct HomelabMomentTests {
    static let now = Date(timeIntervalSince1970: 1_797_547_174)

    @Test func noMomentWithoutAttention() {
        let moments = MomentComposer.compose(MomentContext(now: Self.now, place: .away))
        #expect(!moments.contains { $0.kind == .homelab })
    }

    @Test func criticalLeadsWarningIsACard() {
        for (critical, prominence) in [(true, Moment.Prominence.lead), (false, .card)] {
            let homelab = MomentContext.Homelab(nodesNeedingYou: 1, headline: "node-a: Not reachable", critical: critical)
            let moment = MomentComposer.compose(MomentContext(now: Self.now, place: .away, homelab: homelab))
                .first { $0.kind == .homelab }
            #expect(moment?.prominence == prominence)
            #expect(moment?.route == .homelab)
        }
    }
}
