import Foundation
@testable import Sjel

/// Invented figures for the target weights, the net worth line, the proposals and the sources.
extension FinanceFixtures {
    /// `classes` maps a company of `companies` to its class. The others have none.
    static func targets(_ classes: [String: String], plan: [(String, Double)], missing: Int = 0) throws -> FinanceTargets {
        let total = Double(companies.reduce(0) { $0 + $1.value })
        func eur(_ value: Double) -> String { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value) }
        func pct(_ value: Double) -> String { String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value) }
        let holdings = companies.enumerated().map { index, company in
            let name = classes[company.name]
            return #"{"isin": "XX00000000\#(index + 10)", "name": "\#(company.name)", "value_eur": "\#(company.value).00", "share_pct": "\#(pct(Double(company.value) / total * 100))", "class": \#(name.map { "\"\($0)\"" } ?? "null"), "ter_pct": \#(index == 0 ? "\"0.20\"" : "null"), "currency": \#(index < 3 ? ["\"mixed\"", "\"USD\"", "\"EUR\""][index] : "null")}"#
        }
        let names = plan.map(\.0) + Set(classes.values).subtracting(plan.map(\.0)).sorted()
        let rows = names.map { name in
            let own = companies.filter { classes[$0.name] == name }, value = Double(own.reduce(0) { $0 + $1.value }), actual = value / total * 100
            let target = plan.isEmpty ? nil : plan.first { $0.0 == name }?.1 ?? 0
            return #"{"name": "\#(name)", "in_plan": \#(plan.contains { $0.0 == name }), "value_eur": "\#(eur(value))", "positions": \#(own.count), "actual_pct": "\#(pct(actual))", "target_pct": \#(target.map { "\"\(pct($0))\"" } ?? "null"), "drift_pp": \#(target.map { "\"\(pct(actual - $0))\"" } ?? "null")}"#
        }
        let open = Double(companies.filter { classes[$0.name] == nil }.reduce(0) { $0 + $1.value }) / total * 100
        let drift = plan.map { target in abs(Double(companies.filter { classes[$0.name] == target.0 }.reduce(0) { $0 + $1.value }) / total * 100 - target.1) }.reduce(0, +) / 2
        let decisions = [("tolerable_loss_eur", "How much loss you accept, in euros"), ("goals", "What the money is for, and when you need it"),
                         ("targets", "How to split your securities between classes"), ("monthly_contribution", "How much you invest each month"),
                         ("review_by", "When to look at the plan again")].filter { $0.0 != "targets" || plan.isEmpty }.prefix(missing).map { #"{"key": "\#($0.0)", "text": "\#($0.1)"}"# }
        return try FinanceTargets.decode(Data("""
        {"as_of": "2026-12-22", "securities_eur": "\(eur(total))", "policy": {"ready": \(missing == 0), "missing": [\(decisions.joined(separator: ","))], "problems": []},
         "classes": [\(rows.joined(separator: ","))], "drift_pp": \(open == 0 && !plan.isEmpty ? "\"\(pct(drift))\"" : "null"), "unmapped_pct": "\(pct(open))",
         "holdings": [\(holdings.joined(separator: ","))], "class_names": ["bonds", "equity", "shares"],
         "currencies": [{"currency": "mixed", "value_eur": "11200.00", "share_pct": "26.7"}, {"currency": "USD", "value_eur": "6900.00", "share_pct": "16.4"}, {"currency": "EUR", "value_eur": "3850.00", "share_pct": "9.2"}],
         "currency_known_pct": "52.3", "cost": {"known_pct": "26.7", "known_annual_eur": "22.40", "weighted_pct": null},
         "largest_company": {"name": "Acme Semiconductors", "exposure_eur": "9500.00", "exposure_pct": "22.6"}, "gaps": []}
        """.utf8))
    }

    /// Most holdings have a class, some do not, and three decisions are open.
    static var targets: FinanceTargets {
        get throws {
            var classes = Dictionary(uniqueKeysWithValues: companies.map { ($0.name, "shares") })
            classes["World Index Fund"] = "equity funds"
            classes["Kappa Insurance"] = "bonds"
            for name in ["Rho Mining", "Pi Media", "Omicron Water", "Xi Robotics", "Nu Paper"] { classes[name] = nil }
            return try targets(classes, plan: [("equity funds", 60), ("shares", 25), ("bonds", 15)], missing: 3)
        }
    }

    /// Cash has a long history. The depot starts in June, the loan in August and gets old in November.
    static var worthHistory: FinanceWorthHistory {
        get throws {
            let days = ["2025-12-31", "2026-01-31", "2026-02-28", "2026-03-31", "2026-04-30", "2026-05-31", "2026-06-30", "2026-07-31", "2026-08-31", "2026-09-30", "2026-10-31", "2026-11-30", "2026-12-21"]
            let cash = [12_300, 12_900, 13_600, 14_100, 13_200, 14_800, 15_900, 15_100, 16_400, 17_300, 18_000, 19_100, 19_722]
            let depot = [36_200, 37_900, 36_800, 39_400, 40_100, 41_300, 41_980]
            func points(_ values: [Int], from first: Int, carriedFrom: Int = .max) -> String {
                values.enumerated().map { #"{"date": "\#(days[first + $0])", "value_eur": "\#($1).00", "carried": \#(first + $0 >= carriedFrom)}"# }.joined(separator: ",")
            }
            let total = (8..<days.count).map { cash[$0] + depot[$0 - 6] - 684 }
            return try FinanceWorthHistory.decode(Data("""
            {"as_of": "2026-12-22", "last": "2026-12-21", "total_from": "2026-08-31",
             "series": [{"id": "total", "points": [\(points(total, from: 8, carriedFrom: 11))]}, {"id": "securities", "points": [\(points(depot, from: 6))]}, {"id": "liquid", "points": [\(points(cash, from: 0))]}],
             "starts": [{"name": "Depotbank Depot", "from": "2026-06-12"}, {"name": "Travel card", "from": "2026-08-10"}],
             "ends": [{"name": "Travel card", "to": "2026-10-20"}], "notes": ["Employer shares: no data, so it is not counted."]}
            """.utf8))
        }
    }

    static var proposals: FinanceProposals {
        get throws {
            try FinanceProposals.decode(Data(#"""
            {"proposals": [
              {"id": "2026-12-22T090000-aaaaaa", "seen": "seen-a", "state": "waiting", "title": "Describe a security, change the target weights", "reason": "The fact sheet names both funds as equity. The split follows your note of 20 December.", "by": "Claude", "at": "2026-12-22T09:00:00+01:00", "problem": null,
               "preview": [{"label": "World Index Fund: class", "before": null, "after": "equity funds", "unit": "text"}, {"label": "World Index Fund: yearly cost", "before": "0.30", "after": "0.20", "unit": "pct"},
                           {"label": "Target for shares", "before": "30", "after": "25", "unit": "pct"}]},
              {"id": "2026-12-22T100000-bbbbbb", "seen": "seen-b", "state": "waiting", "title": "Categorize 7 payments", "reason": "Every payment to this shop so far is for groceries.", "by": "Codex", "at": "2026-12-22T10:00:00+01:00", "problem": null,
               "preview": [{"label": "EXAMPLE MARKET 4711", "before": "expenses:uncategorized", "after": "expenses:food:groceries", "unit": "category", "count": 7, "total_eur": "-312.40"}]},
              {"id": "2026-12-20T100000-cccccc", "seen": "seen-c", "state": "outdated", "title": "Proposed change", "reason": "The balance on the statement is higher.", "by": "Claude", "at": "2026-12-20T10:00:00+01:00", "problem": "accounts.toml changed after the agent read it. Reject this proposal and ask for a new one.", "preview": []}]}
            """#.utf8))
        }
    }

    static var sources: FinanceSources {
        get throws {
            try FinanceSources.decode(Data(#"""
            {"as_of": "2026-12-22", "stale_after_days": 35, "sources": [
              {"id": "loose", "name": "Employer shares", "institution": null, "as_of": null, "days_old": null, "how": "No source", "state": "missing", "next": {"action": "none", "text": "No statement yet", "command": null}},
              {"id": "alt-giro", "name": "Altbank Giro", "institution": "Altbank Rheinland", "as_of": "2026-08-03", "days_old": 141, "how": "Bank CSV", "state": "stale", "next": {"action": "add_file", "text": "Export the bookings as CSV in online banking and add the file.", "command": null}},
              {"id": "depot", "name": "Depotbank Depot", "institution": "Depotbank", "as_of": "2026-11-10", "days_old": 42, "how": "Scalable", "state": "stale", "next": {"action": "fetch", "text": "Fetch a new snapshot.", "command": "./finance/finance scalable-fetch"}},
              {"id": "card", "name": "Travel card", "institution": "Nordbank", "as_of": "2026-10-20", "days_old": 63, "how": "Typed value", "state": "stale", "next": {"action": "edit", "text": "Type the value of today.", "command": null}},
              {"id": "nord-giro", "name": "Nordbank Giro", "institution": "Nordbank", "as_of": "2026-12-20", "days_old": 2, "how": "Bank CSV", "state": "current", "next": null},
              {"id": "zins-savings", "name": "Zinsbank Tagesgeld", "institution": "Zinsbank", "as_of": "2026-12-22", "days_old": 0, "how": "Typed value", "state": "current", "next": null}]}
            """#.utf8))
        }
    }
}
