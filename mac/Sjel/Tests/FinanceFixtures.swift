import Foundation
@testable import Sjel

/// A full set of invented figures in a realistic size: 4 banks, 18 companies, 8 places with 10 links.
@MainActor enum FinanceFixtures {
    static let planJSON = Data("""
    {"as_of": "2026-12-22", "from": "2025-12-23",
     "nodes": [
       {"id": "job", "name": "Example Works", "role": "Income", "state": "active", "column": 0, "value_eur": null, "accounts": []},
       {"id": "giro", "name": "Nordbank", "role": "Main account", "state": "active", "column": 1, "value_eur": "4210.55", "accounts": ["nord-giro"]},
       {"id": "old", "name": "Altbank Rheinland", "role": "Old main account", "state": "closing", "column": 1, "value_eur": "312.08", "accounts": ["alt-giro"]},
       {"id": "card", "name": "Travel card", "role": "Card", "state": "active", "column": 2, "value_eur": "-684.20", "accounts": ["card"]},
       {"id": "savings", "name": "Zinsbank", "role": "Emergency reserve", "state": "active", "column": 2, "value_eur": "14500.00", "accounts": ["zins-savings"]},
       {"id": "broker", "name": "Depotbank", "role": "Shares and funds", "state": "active", "column": 3, "value_eur": "42680.00", "accounts": ["depot", "depot-cash"]},
       {"id": "new-broker", "name": "Neudepot", "role": "Index funds only", "state": "planned", "column": 3, "value_eur": null, "accounts": []},
       {"id": "pension", "name": "Pension plan", "role": "Retirement", "state": "planned", "column": 4, "value_eur": null}],
     "links": [
       {"from": "job", "to": "giro", "label": "Salary", "state": "active", "year_eur": "38400.00", "count": 12},
       {"from": "job", "to": "old", "label": "Expense refunds", "state": "ending", "year_eur": "840.00", "count": 5},
       {"from": "old", "to": "giro", "label": "Leftover balance", "state": "ending", "year_eur": "2400.00", "count": 12},
       {"from": "giro", "to": "card", "label": "Card repayment", "state": "active", "year_eur": "9120.40", "count": 12},
       {"from": "giro", "to": "savings", "label": "Reserve", "state": "active", "year_eur": "3600.00", "count": 12},
       {"from": "giro", "to": "broker", "label": "Savings plan", "state": "active", "year_eur": "6000.00", "count": 24},
       {"from": "savings", "to": "broker", "label": "Extra purchase", "state": "active", "year_eur": "1500.00", "count": 1},
       {"from": "savings", "to": "new-broker", "label": "First deposit", "state": "planned", "year_eur": null, "count": null},
       {"from": "broker", "to": "giro", "label": "Dividends", "state": "active", "year_eur": "412.75", "count": 9},
       {"from": "giro", "to": "pension", "label": "Monthly pension contribution", "state": "planned", "year_eur": null, "count": null}],
     "decisions": [
       {"id": "main-account", "title": "Main account", "state": "open", "due": "2026-12-30", "days_left": 8, "choice": null, "note": "Areas/Sample/Main account.md",
        "options": [
          {"name": "Nordbank", "recommended": true, "pros": ["Salary already arrives there", "No monthly fee"], "cons": ["No branch nearby"]},
          {"name": "Altbank Rheinland", "recommended": false, "pros": ["Branch in town"], "cons": ["Fee of €4.90 per month", "Interest-free balance"]}]},
       {"id": "exemption", "title": "Exemption orders for the new year", "state": "open", "due": "2026-12-19", "days_left": -3, "choice": null, "note": null,
        "options": [
          {"name": "Move €300 to Depotbank", "recommended": true, "pros": ["Covers the expected dividends"], "cons": ["Two forms to send"]},
          {"name": "Keep the split", "recommended": false, "pros": ["No work"], "cons": ["Tax is withheld until the tax return"]}]},
       {"id": "pension", "title": "Pension plan provider", "state": "open", "due": null, "days_left": null, "choice": null, "note": null,
        "options": [
          {"name": "Provider One", "recommended": false, "pros": ["Lowest cost", "Wide choice of funds"], "cons": ["App only"]},
          {"name": "Provider Two", "recommended": false, "pros": ["Advice by phone"], "cons": ["Higher cost", "Few funds"]},
          {"name": "Wait a year", "recommended": false, "pros": ["More providers to compare"], "cons": ["No allowance for this year"]}]},
       {"id": "car", "title": "Reserve for a car", "state": "later", "due": "2027-06-30", "days_left": 190, "choice": null, "note": null, "options": []},
       {"id": "card", "title": "Travel card", "state": "decided", "due": null, "days_left": null, "choice": "Keep the free card", "note": "Areas/Sample/Card.md", "options": []}],
     "gaps": [{"text": "Exemption orders for the new year: 3 days overdue."}]}
    """.utf8)

    static var plan: FinancePlan { get throws { try FinancePlan.decode(planJSON) } }

    static let companies: [(name: String, value: Int, gain: Int)] = [
        ("World Index Fund", 11200, 2140), ("Acme Semiconductors", 6900, 2310), ("Beta Works", 3850, -420), ("Gamma Tools", 2900, 610),
        ("Delta Rail", 2450, 180), ("Epsilon Energy Holding", 2100, -260), ("Zeta Foods", 1880, 95), ("Eta Software", 1720, 540), ("Theta Logistics", 1500, -75),
        ("Iota Health", 1340, 210), ("Kappa Insurance", 1180, 160), ("Lambda Motors", 1050, -310), ("Mu Telecom", 940, 40), ("Nu Paper", 820, -15),
        ("Xi Robotics", 760, 220), ("Omicron Water", 610, 35), ("Pi Media", 430, -120), ("Rho Mining", 350, 12),
    ]

    private static let posix = Locale(identifier: "en_US_POSIX")
    private static func money(_ value: Double) -> String { String(format: "%.2f", locale: posix, value) }
    private static func share(_ value: Double, of total: Double) -> String { String(format: "%.1f", locale: posix, value / total * 100) }
    private static var securities: Double { Double(companies.reduce(0) { $0 + $1.value }) }

    static var netWorth: NetWorth {
        get throws {
            let list = companies.map { company in
                let value = Double(company.value)
                return #"{"name": "\#(company.name)", "value_eur": "\#(money(value))", "share_pct": "\#(share(value, of: securities))", "gain_eur": "\#(money(Double(company.gain)))", "positions": 1}"#
            }.joined(separator: ",")
            let positions = companies.enumerated().map { index, company in
                let value = Double(company.value)
                return #"{"name": "\#(company.name)", "isin": "XX00000000\#(index + 10)", "account": "depot", "company": "\#(company.name)", "value_eur": "\#(money(value))", "gain_eur": "\#(money(Double(company.gain)))", "share_pct": "\#(share(value, of: securities))"}"#
            }.joined(separator: ",")
            return try NetWorth.decode(Data("""
            {"as_of": "2026-12-22", "complete": false, "total_eur": "61018.43", "assets_eur": "61702.63", "debts_eur": "-684.20", "sale_plan": "/sample/plan.toml",
             "by_kind": [{"kind": "cash", "total_eur": "5222.63", "share_pct": "8.5"}, {"kind": "savings", "total_eur": "14500.00", "share_pct": "23.5"},
                         {"kind": "securities", "total_eur": "41980.00", "share_pct": "68.0"}, {"kind": "debt", "total_eur": "-684.20", "share_pct": null}],
             "accounts": [
               {"id": "nord-giro", "name": "Nordbank Giro", "institution": "Nordbank", "kind": "cash", "value_eur": "4210.55", "as_of": "2026-12-20", "days_old": 2, "source": "ledger", "stale": false},
               {"id": "card", "name": "Travel card", "institution": "Nordbank", "kind": "debt", "value_eur": "-684.20", "as_of": "2026-12-20", "days_old": 2, "source": "ledger", "stale": false},
               {"id": "alt-giro", "name": "Altbank Giro", "institution": "Altbank Rheinland", "kind": "cash", "value_eur": "312.08", "as_of": "2026-08-03", "days_old": 141, "source": "ledger", "stale": true},
               {"id": "zins-savings", "name": "Zinsbank Tagesgeld", "institution": "Zinsbank", "kind": "savings", "value_eur": "14500.00", "as_of": "2026-12-22", "days_old": 0, "source": "manual", "stale": false},
               {"id": "depot", "name": "Depotbank Depot", "institution": "Depotbank", "kind": "securities", "value_eur": "41980.00", "as_of": "2026-12-21", "days_old": 1, "source": "snapshot", "stale": false},
               {"id": "depot-cash", "name": "Depotbank cash", "institution": "Depotbank", "kind": "cash", "value_eur": "700.00", "as_of": "2026-12-21", "days_old": 1, "source": "snapshot", "stale": false},
               {"id": "loose", "name": "Employer shares", "institution": null, "kind": "securities", "value_eur": null, "as_of": null, "days_old": null, "source": "missing", "stale": false}],
             "gaps": [{"account": "alt-giro", "reason": "stale", "text": "Altbank Giro: last data 141 days old."}, {"account": "loose", "reason": "missing", "text": "Employer shares: no statement yet."}],
             "companies": [\(list)], "positions": [\(positions)]}
            """.utf8))
        }
    }

    static var risk: PortfolioRisk {
        get throws {
            let extra = ["Acme Semiconductors": 2600.0, "Beta Works": 900.0]
            let list = companies.map { company in
                let value = Double(company.value), exposure = value + (extra[company.name] ?? 0)
                return #"{"name": "\#(company.name)", "value_eur": "\#(money(value))", "share_pct": "\#(share(value, of: securities))", "exposure_eur": "\#(money(exposure))", "exposure_pct": "\#(share(exposure, of: securities))", "fund": \#(company.name.hasSuffix("Fund"))}"#
            }.joined(separator: ",")
            return try PortfolioRisk.decode(Data("""
            {"as_of": "2026-12-22", "complete": false, "securities_eur": "41980.00", "net_worth_eur": "61018.43", "effective_holdings": "8.4", "companies": [\(list)],
             "derivatives": [
               {"name": "Acme Semiconductors Turbo", "isin": "XX0000000091", "company": "Acme Semiconductors", "value_eur": "1300.00", "exposure_eur": "3900.00", "leverage": "3.0", "knock_out_fall_pct": "33.3", "stale": false},
               {"name": "Beta Works Open End Turbo", "isin": "XX0000000092", "company": "Beta Works", "value_eur": "450.00", "exposure_eur": "1350.00", "leverage": "3.0", "knock_out_fall_pct": "31.8", "stale": true}],
             "crashes": [
               {"fall_pct": "20.0", "securities_after_eur": "32884.00", "loss_eur": "9096.00", "loss_pct": "21.7", "net_worth_after_eur": "51922.43", "knocked_out": []},
               {"fall_pct": "40.0", "securities_after_eur": "24138.00", "loss_eur": "17842.00", "loss_pct": "42.5", "net_worth_after_eur": "43176.43", "knocked_out": ["Acme Semiconductors Turbo", "Beta Works Open End Turbo"]},
               {"fall_pct": "60.0", "securities_after_eur": "16092.00", "loss_eur": "25888.00", "loss_pct": "61.7", "net_worth_after_eur": "35130.43", "knocked_out": ["Acme Semiconductors Turbo", "Beta Works Open End Turbo"]}],
             "single_falls": [
               {"name": "Acme Semiconductors", "fall_pct": "50.0", "loss_eur": "4100.00", "loss_pct": "6.7", "knocked_out": ["Acme Semiconductors Turbo"]},
               {"name": "Beta Works", "fall_pct": "50.0", "loss_eur": "2150.00", "loss_pct": "3.5", "knocked_out": ["Beta Works Open End Turbo"]},
               {"name": "Gamma Tools", "fall_pct": "50.0", "loss_eur": "1450.00", "loss_pct": "2.4", "knocked_out": []}],
             "gaps": [{"text": "Employer shares: no statement yet."}]}
            """.utf8))
        }
    }

    static var tax: TaxYear {
        get throws {
            func months(_ amounts: [Double]) -> String {
                "[" + amounts.enumerated().map { index, amount in
                    #"{"month": "2026-\#(String(format: "%02d", index + 1))", "interest_eur": "\#(money(amount))", "dividends_eur": "0.00"}"#
                }.joined(separator: ",") + "]"
            }
            return try TaxYear.decode(Data("""
            {"year": 2026, "as_of": "2026-12-22", "complete": false, "allowance_eur": "1000.00", "ordered_eur": "950.00", "used_eur": "561.40", "unassigned_eur": "50.00",
             "institutions": [
               {"name": "Zinsbank", "interest_eur": "286.40", "dividends_eur": "0.00", "tax_booked_eur": "0.00", "income_to": "2026-12-01", "order_eur": "500.00", "used_eur": "286.40", "left_eur": "213.60",
                "stock_loss_eur": "0.00", "other_loss_eur": "0.00", "status_as_of": "2026-12-20", "months": \(months([28.1, 26.4, 27.2, 25.9, 25.1, 24.8, 24.6, 23.9, 23.2, 22.8, 21.9, 12.5]))},
               {"name": "Depotbank", "interest_eur": "31.20", "dividends_eur": "412.75", "tax_booked_eur": "-38.12", "income_to": "2026-12-15", "order_eur": "400.00", "used_eur": "275.00", "left_eur": "125.00",
                "stock_loss_eur": "318.60", "other_loss_eur": "88.10", "status_as_of": "2026-12-22", "months": \(months([3.1, 2.9, 2.8, 2.7, 2.7, 2.6, 2.6, 2.5, 2.4, 2.4, 2.3, 2.2]))},
               {"name": "Nordbank", "interest_eur": "18.90", "dividends_eur": "0.00", "tax_booked_eur": "2.15", "income_to": "2026-12-01", "order_eur": "50.00", "used_eur": "0.00", "left_eur": "50.00",
                "stock_loss_eur": "0.00", "other_loss_eur": "0.00", "status_as_of": "2026-11-30", "months": \(months([0, 0, 0, 0, 0, 0, 2.1, 2.8, 3.2, 3.5, 3.6, 3.7]))},
               {"name": "Altbank Rheinland", "interest_eur": null, "dividends_eur": null, "tax_booked_eur": null, "income_to": null, "order_eur": null, "used_eur": null, "left_eur": null,
                "stock_loss_eur": null, "other_loss_eur": null, "status_as_of": null, "months": []}],
             "gaps": [{"institution": "Altbank Rheinland", "text": "Altbank Rheinland: exemption order not checked."}]}
            """.utf8))
        }
    }

    static var overview: FinanceOverview {
        get throws {
            let rows: [(month: String, income: Int, spending: Int, checked: Bool)] = [
                ("2025-12", 3200, 2710, true), ("2026-01", 3200, 2240, true), ("2026-02", 3200, 1980, true), ("2026-03", 3380, 2105, true),
                ("2026-04", 3200, 2390, true), ("2026-05", 0, 0, false), ("2026-06", 4650, 3120, true), ("2026-07", 3200, 3480, true),
                ("2026-08", 3200, 2270, true), ("2026-09", 3240, 2050, false), ("2026-10", 3200, 2190, true), ("2026-11", 5900, 2860, false),
            ]
            let months = rows.map { row in
                #"{"month": "\#(row.month)", "rows": \#(row.income == 0 ? 0 : 40), "income": "\#(row.income).00", "spending": "\#(row.spending).00", "net": "\#(row.income - row.spending).00", "statement_checked": \#(row.checked)}"#
            }.joined(separator: ",")
            let totals: [(name: String, total: Int, change: String?)] = [
                ("housing", 9840, "0.0"), ("groceries", 4120, "-4.2"), ("travel", 3890, "38.5"), ("transport", 1760, "2.1"), ("restaurants", 1540, "-12.0"),
                ("insurance", 1210, "0.0"), ("health", 860, "15.4"), ("subscriptions", 640, "-8.9"), ("education", 520, nil), ("clothing", 410, "-30.3"), ("gifts", 180, "3.0"),
            ]
            let categories = totals.map { row in
                #"{"category": "\#(row.name)", "total": "\#(row.total).00", "monthly_avg": "\#(money(Double(row.total) / 12))", "change_pct": \#(row.change.map { "\"\($0)\"" } ?? "null")}"#
            }.joined(separator: ",")
            return try FinanceOverview.decode(Data("""
            {"as_of": "2026-12-22",
             "freshness": [{"account": "assets:bank:altbank", "days_since": 141, "stale": true}, {"account": "assets:bank:nordbank", "days_since": 2, "stale": false}, {"account": "liabilities:card", "days_since": 2, "stale": false}],
             "cash_flow": {"months": [\(months)]}, "categories": [\(categories)],
             "last_month": {"month": "2026-11", "spending": "2860.00", "change_pct": "30.6", "statement_checked": false}, "uncategorized": {"count": 7, "total": "184.20"},
             "upcoming": [{"description": "Rent", "next_date": "2027-01-01", "last_eur": "820.00"}, {"description": "Mobile plan", "next_date": "2027-01-03", "last_eur": "19.99"},
                          {"description": "Liability insurance", "next_date": "2027-01-05", "last_eur": "64.80"}, {"description": "Music", "next_date": "2027-01-08", "last_eur": "10.99"}],
             "next_actions": [{"kind": "import", "title": "Import assets:bank:altbank", "command": "./finance/finance ledger-import <export.csv> --account assets:bank:altbank"}]}
            """.utf8))
        }
    }

    static var salePlan: SalePlan {
        get throws {
            func year(_ year: Int, _ base: Int, _ used: Int, _ tax: String, _ loss: String) -> String {
                #"{"institution": "Depotbank", "year": \#(year), "base": "\#(base).00", "used": "\#(used).00", "tax": "\#(tax)", "stock_loss": "\#(loss)", "other_loss": "0.00"}"#
            }
            return try SalePlan.decode(Data("""
            {"Sell all now": {"proceeds": "18400.00", "withheld": "842.60", "after_return": "611.15", "transfer_first": [], "not_sold": [], "years": [\(year(2026, 3195, 125, "842.60", "0.00"))]},
             "Split over two years": {"proceeds": "18400.00", "withheld": "574.90", "after_return": "347.20", "transfer_first": [], "not_sold": [],
               "years": [\(year(2026, 1580, 125, "383.70", "0.00")), \(year(2027, 1615, 1000, "191.20", "0.00"))]},
             "Losses first, then gains": {"proceeds": "15150.00", "withheld": "118.30", "after_return": "0.00", "transfer_first": ["Beta Works"], "not_sold": ["Lambda Motors", "Epsilon Energy Holding"],
               "years": [\(year(2026, 449, 125, "118.30", "42.50"))]}}
            """.utf8))
        }
    }

    /// Invented prices: a rise to 140, a fall to 60 and a part recovery.
    static var guide: FinanceGuide {
        get throws {
            func candles(_ count: Int, days: Int, average: Bool) -> String {
                let end = try! Date("2026-12-21T12:00:00Z", strategy: .iso8601)
                let closes = (0..<count).map { index in
                    let part = Double(index) / Double(count - 1)
                    return (part < 0.4 ? 90 + 125 * part : part < 0.8 ? 140 - 200 * (part - 0.4) : 60 + 100 * (part - 0.8)) + (index % 2 == 0 ? 4 : -4)
                }
                return closes.enumerated().map { index, close in
                    let day = end.addingTimeInterval(-86_400 * Double(days * (count - 1 - index))).formatted(.iso8601.year().month().day())
                    let mean = average && index >= 19 ? "\"\(money(closes[(index - 19)...index].reduce(0, +) / 20))\"" : "null"
                    return #"{"start": "\#(day)", "low_eur": "\#(money(close - 5))", "high_eur": "\#(money(close + 5))", "close_eur": "\#(money(close))", "average_eur": \#(mean)}"#
                }.joined(separator: ",")
            }
            func chart(_ name: String, _ knockOut: String) -> String {
                """
                {"name": "\(name)", "price_eur": "84.00", "price_at": "2026-12-22T14:00:00Z", "high_eur": "149.00", "low_eur": "51.00", "below_high_pct": "43.6",
                 "averages": [{"weeks": 10, "eur": "71.20"}, {"weeks": 20, "eur": "82.40"}, {"weeks": 40, "eur": "104.10"}], "average_weeks": 20, "knock_out_eur": \(knockOut),
                 "weeks": [\(candles(52, days: 7, average: true))], "months": [\(candles(28, days: 30, average: false))]}
                """
            }
            return try FinanceGuide.decode(Data("""
            {"as_of": "2026-12-22", "limit_pct": "15",
             "money": {"reserve": {"account": "Zinsbank Tagesgeld", "target_eur": "20000.00", "have_eur": "14500.00", "missing_eur": "5500.00"},
                       "keep": {"account": "Nordbank Giro", "target_eur": "600.00", "have_eur": "4210.55", "missing_eur": "0.00"},
                       "liquid_eur": "19722.63", "bills_eur": "684.20", "bills_exceed_keep": true, "free_eur": "1240.00"},
             "over_limit": [{"company": "Acme Semiconductors", "exposure_pct": "22.6"}],
             "positions": [
               {"name": "Gamma Tools", "company": "Gamma Tools", "isin": "XX0000000013", "certificate": false, "quantity": "34", "unit_eur": "84.00", "value_eur": "2856.00", "cost_eur": "2290.00", "gain_eur": "566.00",
                "exposure_pct": "6.9", "over_limit_eur": "0.00", "after_steps_pct": "4.8", "chart": \(chart("Gamma Tools", "null")),
                "trades": [{"date": "2024-12-03", "side": "buy", "quantity": "40", "price_eur": "67.35"}, {"date": "2026-05-11", "side": "sell", "quantity": "6", "price_eur": "139.00"}],
                "steps": [{"when": "above", "price_eur": "82.00", "away_pct": "-2.4", "quantity": "5", "unit_eur": "82.00", "proceeds_eur": "410.00", "gain_eur": "73.25", "state": "decided", "reached": true, "note": null},
                          {"when": "above", "price_eur": "110.00", "away_pct": "+31.0", "quantity": "5", "unit_eur": "110.00", "proceeds_eur": "550.00", "gain_eur": "213.25", "state": "proposed", "reached": false, "note": null},
                          {"when": "below", "price_eur": "60.00", "away_pct": "-28.6", "quantity": null, "unit_eur": "60.00", "proceeds_eur": null, "gain_eur": null, "state": "proposed", "reached": false, "note": "Decide again"}]},
               {"name": "Acme Semiconductors Turbo", "company": "Acme Semiconductors", "isin": "XX0000000091", "certificate": true, "quantity": "260", "unit_eur": "5.00", "value_eur": "1300.00", "cost_eur": "520.00", "gain_eur": "780.00",
                "exposure_pct": "22.6", "over_limit_eur": "3203.00", "after_steps_pct": "18.0", "chart": \(chart("Acme share", "\"38.00\"")),
                "trades": [{"date": "2025-01-14", "side": "buy", "quantity": "260", "price_eur": "2.00"}],
                "steps": [{"when": "above", "price_eur": "120.00", "away_pct": "+42.9", "quantity": "100", "unit_eur": "8.91", "proceeds_eur": "891.30", "gain_eur": "691.30", "state": "proposed", "reached": false, "note": null}]}],
             "gaps": []}
            """.utf8))
        }
    }

    static var flows: FinanceFlows {
        get throws {
            func period(_ id: String, _ months: Int, _ factor: Double) -> String {
                func eur(_ value: Double) -> String { "\"\(money(value * factor))\"" }
                return """
                {"id": "\(id)", "months": \(months), "from": "2025-12-01", "to": "2026-11-30", "total_eur": \(eur(39_450)), "uncategorized_pct": "12.4",
                 "incoming": [{"name": "Salary", "kind": "income", "eur": \(eur(38_400))}, {"name": "Refunds", "kind": "refund", "eur": \(eur(700))}, {"name": "Interest", "kind": "income", "eur": \(eur(350))}],
                 "outgoing": [{"name": "Kept", "kind": "savings", "eur": \(eur(5_550)), "parts": []}, {"name": "Invested", "kind": "invested", "eur": \(eur(6_000)), "parts": []},
                   {"name": "Housing", "kind": "spending", "eur": \(eur(9_840)), "parts": []},
                   {"name": "Food", "kind": "spending", "eur": \(eur(7_360)), "parts": [{"name": "Groceries", "eur": \(eur(4_120))}, {"name": "Dining out", "eur": \(eur(2_140))}, {"name": "Bakery", "eur": \(eur(700))}, {"name": "Other", "eur": \(eur(400))}]},
                   {"name": "Travel", "kind": "spending", "eur": \(eur(5_890)), "parts": [{"name": "Lodging", "eur": \(eur(3_900))}, {"name": "Rail", "eur": \(eur(1_990))}]},
                   {"name": "Not categorized", "kind": "spending", "eur": \(eur(3_460)), "parts": []},
                   {"name": "Subscriptions", "kind": "spending", "eur": \(eur(1_050)), "parts": [{"name": "Cloud", "eur": \(eur(800))}, {"name": "Telecom", "eur": \(eur(250))}]},
                   {"name": "Other", "kind": "spending", "eur": \(eur(300)), "parts": []}]}
                """
            }
            return try FinanceFlows.decode(Data("""
            {"as_of": "2026-12-22", "periods": [\(period("year", 12, 1)), \(period("half_year", 6, 0.5)), \(period("month", 1, 0.08))]}
            """.utf8))
        }
    }

    static func store() throws -> FinanceStore {
        let overview = try overview, netWorth = try netWorth, tax = try tax, risk = try risk, plan = try plan, salePlan = try salePlan, guide = try guide, flows = try flows
        let targets = try targets, worthHistory = try worthHistory, sources = try sources
        return FinanceStore(overview: .init { .success(overview) }, netWorth: .init { .success(netWorth) }, taxYear: .init { .success(tax) },
                            risk: .init { .success(risk) }, plan: .init { .success(plan) },
                            guide: .init { .success(guide) }, flows: .init { .success(flows) },
                            targets: .init { .success(targets) }, worthHistory: .init { .success(worthHistory) }, sources: .init { .success(sources) }, loadPlan: { _ in .success(salePlan) })
    }
}
