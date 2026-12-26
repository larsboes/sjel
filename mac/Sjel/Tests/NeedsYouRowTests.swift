import Foundation
import Testing
@testable import Sjel

/// Verdicts that lapsed for the same reason share one Needs You row, and no item gets lost.
struct NeedsYouRowTests {
    private func finding(_ id: String, kind: String?, hardGate: Bool = false) -> NeedsYouStep {
        .finding(SecurityDigestItem(id: id, kind: kind, target: id, title: "Re-check \(id)", why: "", actionCommand: "",
                                    score: 1, hardGate: hardGate, autoFixable: false))
    }

    @Test func groupsLapsedVerdictsByReason() {
        let steps = [
            finding("fix", kind: "vulnerabilities"),
            finding("a", kind: "verdict-expired"),
            finding("pin", kind: "version-pin"),
            finding("drift", kind: "signing-drift"),
            finding("b", kind: "verdict-expired"),
            finding("urgent", kind: "verdict-expired", hardGate: true),
            finding("old", kind: nil),
        ]
        let rows = SecurityDecisions.rows(steps)
        #expect(rows.map(\.id) == ["finding:fix", "lapsed:verdict-expired", "finding:pin", "finding:drift", "finding:urgent", "finding:old"])
        guard case .lapsed(.expired, let group) = rows[1] else { Issue.record("The second row is a group."); return }
        #expect(group.map(\.id) == ["finding:a", "finding:b"])

        // Each step stays reachable exactly once.
        let shown = rows.flatMap { row in
            switch row {
            case .step(let step): [step.id]
            case .lapsed(_, let group): group.map(\.id)
            }
        }
        #expect(shown.sorted() == steps.map(\.id).sorted())
    }

    @Test func oneLapsedVerdictKeepsItsRow() {
        #expect(SecurityDecisions.rows([finding("a", kind: "verdict-expired")]).map(\.id) == ["finding:a"])
        #expect(SecurityDecisions.rows([]).isEmpty)
    }

    @Test func readsTheKindFromTheSnapshot() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = #"{"id":"x","target":"Old","kind":"verdict-expired","title":"t","why":"w","action_command":"","score":76,"hard_gate":false,"auto_fixable":false}"#
        let item = try decoder.decode(SecurityDigestItem.self, from: Data(json.utf8))
        #expect(NeedsYouStep.finding(item).lapseReason == .expired)
    }
}
