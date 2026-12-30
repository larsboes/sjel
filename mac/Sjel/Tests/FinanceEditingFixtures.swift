import Foundation
@testable import Sjel

/// Stands in for the finance command. It keeps the inputs and never starts a process.
actor FinanceEditScript {
    private(set) var applied: [Data] = []
    private(set) var intakes: [Data] = []
    private(set) var undone: [String] = []
    private(set) var decided: [String] = []
    private(set) var loads: [String: Int] = [:]
    private var applyResults: [Result<FinanceEditResult, FinanceCLIError>]
    private var inboxResults: [Result<FinanceInbox, FinanceCLIError>]
    private var undoResults: [Result<FinanceUndo, FinanceCLIError>]
    private var paymentResults: [Result<FinancePayments, FinanceCLIError>]
    private var proposalResults: [Result<FinanceProposals, FinanceCLIError>]

    init(apply: [Result<FinanceEditResult, FinanceCLIError>] = [], inbox: [Result<FinanceInbox, FinanceCLIError>] = [],
         undo: [Result<FinanceUndo, FinanceCLIError>] = [], payments: [Result<FinancePayments, FinanceCLIError>] = [], proposals: [Result<FinanceProposals, FinanceCLIError>] = []) {
        applyResults = apply
        inboxResults = inbox
        undoResults = undo
        paymentResults = payments
        proposalResults = proposals
    }

    func apply(_ input: Data) -> Result<FinanceEditResult, FinanceCLIError> { applied.append(input); return applyResults.removeFirst() }
    func inbox(_ input: Data) -> Result<FinanceInbox, FinanceCLIError> { intakes.append(input); return inboxResults.removeFirst() }
    func undo(_ id: String) -> Result<FinanceUndo, FinanceCLIError> { undone.append(id); return undoResults.removeFirst() }
    func accept(_ id: String, _ seen: String) -> Result<FinanceEditResult, FinanceCLIError> { decided.append("accept \(id) \(seen)"); return applyResults.removeFirst() }
    func reject(_ id: String) -> Result<FinanceRejection, FinanceCLIError> { decided.append("reject \(id)"); return .success(.init(changeId: "r1")) }
    /// The last answer stays.
    func proposals() -> Result<FinanceProposals, FinanceCLIError> {
        count("proposals")
        return proposalResults.count > 1 ? proposalResults.removeFirst() : proposalResults.first ?? .success(.init(proposals: []))
    }
    func count(_ name: String) { loads[name, default: 0] += 1 }
    func payments(_ fallback: FinancePayments) -> Result<FinancePayments, FinanceCLIError> {
        count("payments")
        return paymentResults.isEmpty ? .success(fallback) : paymentResults.removeFirst()
    }
}

extension FinanceFixtures {
    static var payments: FinancePayments {
        get throws {
            let names = ["Hotel Example Alps", "REWE MARKT 4711", "Example Garage", "Stadtwerke Sample", "Buchladen Muster", "REWE MARKT 0815", "Cafe Beispiel"]
            let rows = (0..<24).map { index in
                let name = names[index % names.count], shared = name.hasPrefix("REWE")
                return #"{"id": "p\#(index)", "date": "2026-11-\#(String(format: "%02d", 28 - index))", "description": "\#(name)", "account": "assets:bank:\#(index % 3 == 0 ? "ing" : "nordbank")", "amount_eur": "-\#(480 - index * 19).40", "category": "expenses:uncategorized", "uncategorized": true, "merchant": \#(shared ? "\"rewe markt\"" : index % 2 == 0 ? "null" : "\"\(name.lowercased())\""), "same_merchant": {"count": \#(shared ? 7 : 1), "total_eur": "-\#(shared ? "312.40" : "\(480 - index * 19).40")"}}"#
            }.joined(separator: ",")
            return try FinancePayments.decode(Data(#"{"categories": ["expenses:dining-out", "expenses:food:groceries", "expenses:housing", "expenses:travel:lodging", "expenses:uncategorized", "income:salary", "transfers:own"], "payments": [\#(rows)]}"#.utf8))
        }
    }

    static var allPayments: FinancePayments {
        get throws {
            let open = try payments
            let sorted = try FinancePayments.decode(Data(#"""
            {"categories": ["expenses:food:groceries", "income:salary"], "payments": [
              {"id": "s1", "date": "2026-12-20", "description": "EDEKA SAMPLE", "account": "liabilities:card:amex-platinum", "account_name": "Amex Platinum", "amount_eur": "-23.10", "category": "expenses:food:groceries", "uncategorized": false, "merchant": "edeka sample", "same_merchant": {"count": 1, "total_eur": "-23.10"}},
              {"id": "s2", "date": "2026-12-01", "description": "Example Works Salary", "account": "assets:bank:nordbank", "amount_eur": "3200.00", "category": "income:salary", "uncategorized": false, "merchant": null, "same_merchant": {"count": 1, "total_eur": "3200.00"}}]}
            """#.utf8))
            return FinancePayments(categories: open.categories, payments: sorted.payments + open.payments)
        }
    }

    /// Agrees with `guide` and `netWorth`.
    static var values: FinanceValues {
        get throws {
            try FinanceValues.decode(Data(#"""
            {"rules": {"limit_pct": "15", "reserve_eur": "20000.00", "keep_eur": "600.00"},
             "pending": [{"index": 0, "name": "Train tickets", "amount_eur": "120.00"}, {"index": 1, "name": "Shoes", "amount_eur": "89.90"}],
             "steps": [{"position": 0, "step": 0, "name": "Gamma Tools", "when": "above", "price_eur": "82.00", "quantity": "5", "state": "decided"},
                       {"position": 0, "step": 1, "name": "Gamma Tools", "when": "above", "price_eur": "110.00", "quantity": "5", "state": "proposed"},
                       {"position": 0, "step": 2, "name": "Gamma Tools", "when": "below", "price_eur": "60.00", "quantity": null, "state": "proposed"},
                       {"position": 1, "step": 0, "name": "Acme Semiconductors Turbo", "when": "above", "price_eur": "120.00", "quantity": "100", "state": "proposed"}],
             "accounts": [{"id": "zins-savings", "name": "Zinsbank Tagesgeld", "value_eur": "14500.00", "as_of": "2026-12-01"}, {"id": "card", "name": "Travel card", "value_eur": "-684.20", "as_of": "2026-12-20"}]}
            """#.utf8))
        }
    }

    static var history: FinanceHistory {
        get throws {
            try FinanceHistory.decode(Data(#"""
            {"changes": [
              {"id": "c3", "kind": "edit", "label": "Change the rules", "at": "2026-12-22T16:40:00+01:00", "undone": true, "can_undo": false},
              {"id": "c2", "kind": "edit", "label": "Categorize 7 payments", "at": "2026-12-22T16:31:00+01:00", "undone": false, "can_undo": true},
              {"id": "c1", "kind": "import", "label": "Import of 2 files with 43 new bookings", "at": "2026-12-20T09:05:00+01:00", "undone": false, "can_undo": false}]}
            """#.utf8))
        }
    }

    static func inboxFile(_ name: String, _ state: String, institution: String? = "Amex", account: String? = nil, message: String = "", new: Int = 0, unsorted: Int = 0,
                          questions: [String] = [], matches: String = "[]") -> String {
        func text(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
        return """
        {"path": "/sample/\(name)", "name": "\(name)", "institution": \(text(institution)), "kind": "transactions", "account": \(text(account)), "state": "\(state)", "message": "\(message)",
         "period": {"from": "2026-10-20", "to": "2026-11-19"}, "new_count": \(new), "known_count": 0, "uncategorized_count": \(unsorted), "questions": [\(questions.map { "\"\($0)\"" }.joined(separator: ","))],
         "matches": \(matches), "file_to": null}
        """
    }

    static func inbox(_ files: [String], change: String? = nil) throws -> FinanceInbox {
        try FinanceInbox.decode(Data("""
        {"accounts": [{"id": "assets:bank:ing", "name": "ING"}, {"id": "liabilities:card:amex", "name": "Amex"}], "files": [\(files.joined(separator: ","))], "change_id": \(change.map { "\"\($0)\"" } ?? "null")}
        """.utf8))
    }

    static func editor(_ script: FinanceEditScript = FinanceEditScript()) throws -> FinanceEditor {
        let open = try payments, all = try allPayments, values = try values, history = try history
        return FinanceEditor(client: .init(
            payments: { everything in
                if everything { await script.count("all"); return .success(all) }
                return await script.payments(open)
            },
            values: { await script.count("values"); return .success(values) },
            history: { await script.count("history"); return .success(history) },
            apply: { await script.apply($0) }, inbox: { await script.inbox($0) }, undo: { await script.undo($0) },
            proposals: { await script.proposals() }, accept: { await script.accept($0, $1) }, reject: { await script.reject($0) }
        ))
    }

    /// A store whose feeds count their runs in the script.
    static func store(_ script: FinanceEditScript, editor: FinanceEditor) throws -> FinanceStore {
        let overview = try overview, netWorth = try netWorth, tax = try tax, risk = try risk, plan = try plan, salePlan = try salePlan, guide = try guide, flows = try flows
        let targets = try targets, worthHistory = try worthHistory, sources = try sources
        return FinanceStore(overview: .init { await script.count("overview"); return .success(overview) }, netWorth: .init { await script.count("netWorth"); return .success(netWorth) },
                            taxYear: .init { await script.count("tax"); return .success(tax) }, risk: .init { await script.count("risk"); return .success(risk) },
                            plan: .init { await script.count("plan"); return .success(plan) }, guide: .init { await script.count("guide"); return .success(guide) },
                            flows: .init { await script.count("flows"); return .success(flows) },
                            targets: .init { await script.count("targets"); return .success(targets) }, worthHistory: .init { await script.count("worthHistory"); return .success(worthHistory) },
                            sources: .init { await script.count("sources"); return .success(sources) }, loadPlan: { _ in .success(salePlan) }, editor: editor)
    }
}
