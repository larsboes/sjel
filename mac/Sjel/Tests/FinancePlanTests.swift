import Foundation
import SjelKit
import SwiftUI
import Testing
@testable import Sjel

/// Invented figures only. No ledger, no uv run.
@MainActor struct FinancePlanTests {
    @Test static func decodesThePlanWithItsNulls() throws {
        let plan = try FinanceFixtures.plan
        #expect(plan.asOf == "2026-12-22" && plan.from == "2025-12-23")
        #expect(plan.nodes.count == 8 && plan.links.count == 10)
        #expect(plan.nodes.map(\.state).contains(.closing) && plan.nodes[0].valueEur == nil && plan.nodes[7].accounts == nil)
        let planned = plan.links[7]
        #expect(planned.state == .planned && planned.yearEur == nil && planned.count == nil)
        #expect(plan.decisions.map(\.state) == [.open, .open, .open, .later, .decided])
        #expect(plan.openDecisions.map(\.id) == ["exemption", "main-account", "pension"], "by due date, then those without one")
        let undated = plan.decisions[2]
        #expect(undated.due == nil && undated.daysLeft == nil && undated.choice == nil && undated.note == nil && !undated.isOverdue)
        #expect(plan.openDecisions.map(\.timeLeft) == ["3 days overdue", "8 days left", "No due date"])
        #expect(plan.decisions[1].isOverdue && plan.decisions[4].choice == "Keep the free card")
        #expect(plan.sentence(planned) == "First deposit from Zinsbank to Neudepot, yearly amount unknown, planned")

        let empty = try FinancePlan.decode(Data(#"{"as_of": "2026-12-22", "from": "2025-12-23", "nodes": [], "links": [], "decisions": [], "gaps": [{"text": "No plan file."}]}"#.utf8))
        #expect(empty.nodes.isEmpty && empty.openDecisions.isEmpty && empty.gaps.map(\.text) == ["No plan file."])
    }

    @Test static func findsTheAccountsOfAPlaceAndABank() throws {
        let plan = try FinanceFixtures.plan, worth = try FinanceFixtures.netWorth
        #expect(plan.accounts(of: plan.nodes[5], in: worth.accounts).map(\.id) == ["depot", "depot-cash"])
        #expect(plan.accounts(of: plan.nodes[7], in: worth.accounts).isEmpty)
        #expect(worth.accountGroups.map(\.institution) == ["Nordbank", "Altbank Rheinland", "Zinsbank", "Depotbank", nil])
        #expect(worth.accountGroups[3].accounts.map(\.id) == ["depot", "depot-cash"])
    }

    // MARK: - Map

    @Test(arguments: [500, 640, 936, 1336, 1800] as [CGFloat]) static func theMapHasNoOverlap(width: CGFloat) throws {
        let plan = try FinanceFixtures.plan
        let layout = FinanceMapDrawing(plan: plan, width: width).layout
        #expect(layout.nodes.count == 8 && layout.routes.count == 10)
        expectNoOverlap(layout)
        // Forward links end on the left side of the target, the others on its right side.
        for route in layout.routes {
            let link = plan.links[route.link], from = try #require(layout.nodes[link.from]), to = try #require(layout.nodes[link.to])
            #expect(route.pointsRight == (from.minX < to.minX))
            #expect(abs(route.tip.x - (route.pointsRight ? to.minX : to.maxX)) < 0.01 && to.minY < route.tip.y && route.tip.y < to.maxY)
            #expect(abs(route.curves[0].start.x - (from.minX <= to.minX ? from.maxX : from.minX)) < 0.01)
        }
        if width >= 1336 { #expect(layout.size.width <= width, "the wide map needs no scrolling") }
    }

    @Test static func theMapCopesWithOddPlans() {
        typealias Map = FinanceMapLayout
        let nodes = [("a", 0), ("b", 3), ("c", 3), ("d", 1)].map { Map.Node(id: $0.0, column: $0.1, height: 60) }
        func link(_ from: String, _ to: String) -> Map.Link { .init(from: from, to: to, label: CGSize(width: 80, height: 34)) }
        // A loop in the last column, both directions, twins, a link to itself and one to nowhere.
        let layout = Map(nodes: nodes, links: [link("b", "c"), link("a", "b"), link("b", "a"), link("a", "b"), link("d", "d"), link("a", "nowhere"), link("d", "c")], width: 900)
        #expect(layout.routes.map(\.link) == [0, 1, 2, 3, 6])
        expectNoOverlap(layout)
        #expect(Map(nodes: [], links: [link("a", "b")], width: 900).size == .zero)
        #expect(Map(nodes: [nodes[0]], links: [], width: 900).nodes.count == 1)
    }

    private static func expectNoOverlap(_ layout: FinanceMapLayout) {
        let bounds = CGRect(origin: .zero, size: layout.size).insetBy(dx: -0.1, dy: -0.1)
        let boxes = layout.nodes.map { id, box in ("node \(id)", box) } + layout.routes.map { ("label \($0.link)", $0.label) }
        for (index, a) in boxes.enumerated() {
            #expect(bounds.contains(a.1), "\(a.0) is outside the map")
            for b in boxes[(index + 1)...] { #expect(!a.1.insetBy(dx: 0.1, dy: 0.1).intersects(b.1), "\(a.0) overlaps \(b.0)") }
        }
        for route in layout.routes {
            for curve in route.curves {
                for step in 0...100 {
                    let point = curve.point(at: CGFloat(step) / 100)
                    for (name, box) in boxes { #expect(!box.insetBy(dx: 0.2, dy: 0.2).contains(point), "link \(route.link) crosses \(name)") }
                }
            }
        }
    }

    // MARK: - Page

    @Test static func remembersTheLastTab() throws {
        let suite = "finance-tab-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try FinanceFixtures.store()
        #expect(FinanceView(store: store, defaults: defaults).selectedTab == .overview)
        FinanceView(store: store, defaults: defaults).open(.taxes)
        #expect(FinanceView(store: store, defaults: defaults).selectedTab == .taxes)
        defaults.set("removed-tab", forKey: FinanceTab.storageKey)
        #expect(FinanceView(store: store, defaults: defaults).selectedTab == .overview)
    }

    @Test static func nextListsDecisionsThenOldData() throws {
        let plan = try FinanceFixtures.plan, worth = try FinanceFixtures.netWorth, tax = try FinanceFixtures.tax
        let rows = FinanceNext(plan: plan, netWorth: worth, tax: tax).rows
        #expect(rows.map(\.tab) == [.plan, .plan, .plan, .accounts, .accounts, .taxes])
        #expect(rows.map(\.isWarning) == [true, false, false, true, true, true])
        #expect(FinanceNext(plan: nil, netWorth: nil, tax: nil).rows.isEmpty)

        let interest = FinanceNext.sum(tax.institutions.map(\.interestEur))
        #expect(interest.text == euros("336.50") && interest.detail == "1 bank unknown")
        #expect(FinanceNext.sum([nil]).text == "Unknown" && FinanceNext.sum(nil).text == nil)
        #expect(try FinanceFixtures.risk.largestCompany?.name == "Acme Semiconductors", "a fund is no company")
        let risk = try PortfolioRisk.decode(Data(#"""
        {"as_of": "2026-12-22", "complete": true, "securities_eur": "1000.00", "net_worth_eur": "1000.00", "effective_holdings": "2.0", "companies": [
         {"name": "Plain", "value_eur": "600.00", "share_pct": "60.0", "exposure_eur": "600.00", "exposure_pct": "60.0", "fund": false},
         {"name": "Turbo", "value_eur": "400.00", "share_pct": "40.0", "exposure_eur": "900.00", "exposure_pct": "90.0", "fund": false}],
         "derivatives": [], "crashes": [], "single_falls": [], "gaps": []}
        """#.utf8))
        #expect(risk.largestCompany?.name == "Turbo", "leverage counts")
    }

    @Test static func shortDecisionsShareARow() throws {
        let open = try FinanceFixtures.plan.openDecisions
        #expect(FinancePlanTab.rows(open, width: 1336).map(\.count) == [2, 1])
        #expect(FinancePlanTab.rows(open, width: 900).map(\.count) == [1, 1, 1])
    }

    /// Set `TEST_RUNNER_SJEL_SNAPSHOT_DIR` to keep the images, as for `TodaySnapshotTests`.
    @Test static func drawsEveryTab() async throws {
        let full = try FinanceFixtures.store()
        let failed = FinanceStore(overview: .init { .failure(.toolMissing) }, netWorth: .init { .failure(.failed("ValueError: bad accounts file")) },
                                  taxYear: .init { .failure(.toolMissing) }, risk: .init { .failure(.toolMissing) },
                                  plan: .init { .failure(.failed("finance.py: error: invalid choice: 'plan'")) }, guide: .init { .failure(.toolMissing) }, flows: .init { .failure(.toolMissing) }, loadPlan: { _ in .failure(.toolMissing) })
        let emptyWorth = try NetWorth.decode(Data(#"""
        {"as_of": "2026-12-22", "complete": true, "total_eur": "0.00", "assets_eur": "0.00", "debts_eur": "0.00", "sale_plan": null,
         "by_kind": [], "accounts": [], "gaps": [], "companies": [], "positions": []}
        """#.utf8))
        let emptyOverview = try FinanceOverview.decode(Data(#"{"as_of": "2026-12-22", "freshness": []}"#.utf8))
        let emptyTax = try TaxYear.decode(Data(#"""
        {"year": 2026, "as_of": "2026-12-22", "complete": true, "allowance_eur": null, "ordered_eur": "0.00", "used_eur": "0.00", "unassigned_eur": null, "institutions": [], "gaps": []}
        """#.utf8))
        let emptyRisk = try PortfolioRisk.decode(Data(#"""
        {"as_of": "2026-12-22", "complete": true, "securities_eur": "0.00", "net_worth_eur": "0.00", "effective_holdings": null,
         "companies": [], "derivatives": [], "crashes": [], "single_falls": [], "gaps": []}
        """#.utf8))
        let emptyPlan = try FinancePlan.decode(Data(#"{"as_of": "2026-12-22", "from": "2025-12-23", "nodes": [], "links": [], "decisions": [], "gaps": []}"#.utf8))
        let empty = FinanceStore(overview: .init { .success(emptyOverview) }, netWorth: .init { .success(emptyWorth) }, taxYear: .init { .success(emptyTax) },
                                 risk: .init { .success(emptyRisk) }, plan: .init { .success(emptyPlan) }, guide: .init { .failure(.toolMissing) }, flows: .init { .failure(.toolMissing) }, loadPlan: { _ in .failure(.toolMissing) })
        for store in [full, failed, empty] { await store.refresh() }

        // Each image is up to tens of megabytes, so the pool frees it before the next one.
        // Without a snapshot directory, render each tab once in light (890) and once in dark (700).
        let layouts: [(CGFloat, ColorScheme)] = TodaySnapshotTests.keepsImages
            ? [CGFloat(700), 890, 1000, 1600].flatMap { w in [ColorScheme.light, .dark].map { (w, $0) } }
            : [(890, .light), (700, .dark)]
        for tab in FinanceTab.allCases {
            // 890 is the page width in the default window, beside the sidebar.
            for (width, scheme) in layouts {
                try autoreleasepool { try draw(full, tab, width, scheme, "\(tab.rawValue)-\(Int(width))") }
            }
            try autoreleasepool {
                try draw(failed, tab, 1000, .light, "\(tab.rawValue)-failed")
                try draw(empty, tab, 1000, .light, "\(tab.rawValue)-empty")
            }
        }
        if TodaySnapshotTests.keepsImages {
            // The card fill on the app's standard translucent window.
            try draw(full, .overview, 1000, .light, "overview-clear", opacity: 0.5)
            try draw(full, .overview, 1000, .dark, "overview-clear", opacity: 0.2)
        }
    }

    @Test static func theSankeyKeepsAmountsAndRoom() throws {
        for (period, width) in zip(try FinanceFixtures.flows.periods, [CGFloat(636), 936, 1336]) {
            let layout = FinanceSankeyLayout(period: period, width: width)
            let hub = try #require(layout.bars.first { $0.name == "All money" })
            // Every band into and out of the middle fills it exactly.
            let into = layout.bands.filter { $0.end.x == hub.frame.minX }.reduce(0) { $0 + $1.height }
            let out = layout.bands.filter { $0.start.x == hub.frame.maxX }.reduce(0) { $0 + $1.height }
            #expect(abs(into - hub.frame.height) < 0.5 && abs(out - hub.frame.height) < 0.5)
            #expect(layout.bars.allSatisfy { $0.frame.minY >= -0.01 && $0.frame.maxY <= layout.size.height + 0.01 && $0.frame.maxX <= width })
            // Labels in one column do not touch.
            for column in Dictionary(grouping: layout.bars, by: \.frame.minX).values {
                let middles = column.map(\.frame.midY).sorted()
                #expect(zip(middles, middles.dropFirst()).allSatisfy { $1 - $0 >= FinanceSankeyLayout.slot })
            }
        }
    }

    @Test static func reachedStepsAndHighBillsComeFirstInNext() throws {
        let rows = FinanceNext(plan: try FinanceFixtures.plan, netWorth: nil, tax: nil, guide: try FinanceFixtures.guide).rows
        #expect(rows[0].text.hasPrefix("Gamma Tools: At") && rows[0].text.hasSuffix("Sell 5?") && rows[0].tab == .investments)
        #expect(rows[1].tab == .plan && rows[1].text.contains("card bills"))
    }

    @Test static func drawsAPositionSinceBuying() throws {
        for position in try FinanceFixtures.guide.positions {
            let image = try #require(TodaySnapshotTests.render(SjelCard { FinancePositionSection(position: position, limitPct: "15", showsAll: true) }.padding(16), width: 680, scheme: .light))
            #expect(TodaySnapshotTests.colors(in: image) > 10)
            try TodaySnapshotTests.save(image, as: "position-\(position.isin)")
        }
    }

    @Test static func drawsTheMapWithASelectionAndAsAList() throws {
        let plan = try FinanceFixtures.plan, accounts = try FinanceFixtures.netWorth.accounts
        for (name, view) in [("selected", FinanceAccountMap(plan: plan, accounts: accounts, width: 1336, selected: "broker")),
                             ("list", FinanceAccountMap(plan: plan, accounts: accounts, width: 1336, showsList: true))] {
            let image = try #require(TodaySnapshotTests.render(SjelCard { view }.padding(16), width: 1400, scheme: .light))
            #expect(TodaySnapshotTests.colors(in: image) > 10)
            try TodaySnapshotTests.save(image, as: "map-\(name)")
        }
    }

    private static func draw(_ store: FinanceStore, _ tab: FinanceTab, _ width: CGFloat, _ scheme: ColorScheme, _ name: String, opacity: Double = 1) throws {
        let label = "\(name)-\(scheme == .dark ? "dark" : "light")", suite = "finance-draw-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(tab.rawValue, forKey: FinanceTab.storageKey)
        let view = FinanceView(store: store, defaults: defaults)
        let page = VStack(spacing: 0) { view.picker; view.page(tab, width: width) }.environment(\.sjelCardOpacity, opacity)
        let image = try #require(TodaySnapshotTests.render(page, width: width, scheme: scheme))
        #expect(TodaySnapshotTests.colors(in: image) > 10, "\(label) is blank")
        #expect(image.size.width == width, "\(label) is wider than its window")
        try TodaySnapshotTests.save(image, as: label)
    }
}
