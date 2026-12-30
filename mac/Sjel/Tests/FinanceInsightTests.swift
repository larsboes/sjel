import Foundation
import SjelKit
import SwiftUI
import Testing
@testable import Sjel

/// Target weights, the net worth line, proposals and data sources. Invented figures only. No uv run.
@MainActor struct FinanceInsightTests {
    // MARK: - Contracts

    @Test static func readsTheTargets() throws {
        let targets = try FinanceFixtures.targets
        #expect(targets.classes.map(\.name) == ["equity funds", "shares", "bonds"] && targets.hasTargets)
        #expect(targets.unmapped.count == 5 && targets.driftPp == nil)
        #expect(targets.currencyText == "Mixed\u{A0}26.7% · USD\u{A0}16.4% · EUR\u{A0}9.2% · unknown\u{A0}47.7%")
        #expect(FinanceTargets.points("20.0") == "+20 pp" && FinanceTargets.points("-0.5") == "−0.5 pp")
        #expect(FinanceTargets.points("0.0") == "On target" && FinanceTargets.points(nil) == "–")
        #expect(FinanceTargets.spokenPoints("-20.0") == "20 percentage points below the target")
    }

    @Test static func aLineTurnsDashedWhereItCarriesAnOldValue() throws {
        let history = try FinanceFixtures.worthHistory
        let total = try #require(history.series.first), runs = FinanceWorthHistory.runs(total)
        #expect(runs.map(\.isCarried) == [false, true])
        #expect(runs.map(\.points.count) == [3, 3], "the runs share the point between them")
        #expect(runs[0].points.last == runs[1].points.first)
        #expect(history.note.contains("Travel card has no earlier value") && history.note.contains("No newer data: Travel card"))
        #expect(FinanceWorthHistory.runs(.init(id: "x", points: Array(total.points.prefix(1)))).isEmpty)
        let empty = try FinanceWorthHistory.decode(Data(#"{"as_of": "2026-12-22", "last": null, "total_from": null, "series": [{"id": "total", "points": []}], "starts": [], "ends": [], "notes": []}"#.utf8))
        #expect(empty.note.isEmpty)
    }

    @Test static func writesAProposalInTheWordsOfTheOwner() throws {
        let proposals = try FinanceFixtures.proposals.proposals
        #expect(proposals.map(\.canAccept) == [true, true, false])
        let rows = proposals[0].preview + proposals[1].preview
        #expect(rows.map { $0.text($0.before) } == ["Not set", "0.30%", "30%", "Uncategorized"])
        #expect(rows.map { $0.text($0.after) } == ["Equity funds", "0.20%", "25%", "Food: Groceries"])
        #expect(proposals[0].time != nil)
    }

    @Test static func splitsTheSourcesByWhatIsDue() throws {
        let sources = try FinanceFixtures.sources
        #expect(sources.due.map(\.id) == ["loose", "alt-giro", "depot", "card"] && sources.current.count == 2)
        #expect(sources.sources[0].age == "no data yet" && sources.sources[5].age.hasSuffix("today"))
    }

    @Test static func anInstrumentLeavesOutWhatDidNotChange() throws {
        let input = try FinanceChange.input([.instrument(isin: "XX0000000010", class: "equity", terPct: "0.2")])
        let changes = try #require(try JSONSerialization.jsonObject(with: input) as? [String: [[String: String]]])
        #expect(changes == ["changes": [["op": "instrument", "isin": "XX0000000010", "class": "equity", "ter_pct": "0.2"]]])
    }

    @Test static func nextNamesAnUnfinishedPlanLast() throws {
        let rows = FinanceNext(plan: try FinanceFixtures.plan, netWorth: nil, tax: nil, targets: try FinanceFixtures.targets).rows
        #expect(rows.suffix(2).map(\.text) == ["5 holdings without a class", "Investment plan: 3 decisions missing"])
        #expect(rows.suffix(2).allSatisfy { $0.tab == .investments && !$0.isWarning })
    }

    // MARK: - Proposals

    @Test static func acceptSendsWhatTheOwnerSawAndReloads() async throws {
        let all = try FinanceFixtures.proposals, rest = FinanceProposals(proposals: Array(all.proposals.dropFirst()))
        let script = FinanceEditScript(apply: [.success(.init(changeId: "c1", changedRows: 0, addedRules: 0))], undo: [.success(.init(id: "c1", label: "x"))],
                                       proposals: [.success(all), .success(rest)])
        let editor = try FinanceFixtures.editor(script), store = try FinanceFixtures.store(script, editor: editor)
        await editor.load(for: .overview)
        await editor.accept(all.proposals[0])
        await editor.refreshing?.value
        #expect(await script.decided == ["accept 2026-12-22T090000-aaaaaa seen-a"])
        #expect(editor.proposals.value == rest && editor.notice?.undoID == "c1" && !editor.isWriting)
        #expect(await script.loads["targets"] == 1 && store.targets.value != nil)
        await editor.undo("c1")
        #expect(await script.undone == ["c1"])
    }

    @Test static func aRefusedAcceptShowsWhyAndReloadsTheCards() async throws {
        let all = try FinanceFixtures.proposals
        let script = FinanceEditScript(apply: [.failure(.failed("accounts.toml changed after the agent read it."))], proposals: [.success(all)])
        let editor = try FinanceFixtures.editor(script)
        _ = try FinanceFixtures.store(script, editor: editor)
        await editor.accept(all.proposals[0])
        #expect(editor.notice == .init(text: "accounts.toml changed after the agent read it.", isError: true))
        #expect(await script.loads["proposals"] == 1)
        #expect(await script.loads["targets"] == nil, "nothing changed, so no figure reloads")
    }

    @Test static func rejectCanBeUndone() async throws {
        let all = try FinanceFixtures.proposals, script = FinanceEditScript(proposals: [.success(all)])
        let editor = try FinanceFixtures.editor(script)
        await editor.reject(all.proposals[1])
        #expect(await script.decided == ["reject 2026-12-22T100000-bbbbbb"])
        #expect(editor.notice?.undoID == "r1" && editor.notice?.isError == false)
    }

    @Test static func aClassReloadsOnlyTheTargets() async throws {
        let script = FinanceEditScript(apply: [.success(.init(changeId: "c1", changedRows: 0, addedRules: 0))])
        let editor = try FinanceFixtures.editor(script), store = try FinanceFixtures.store(script, editor: editor)
        #expect(await editor.save([.instrument(isin: "XX0000000010", class: "equity")], effect: .instruments) { _ in "Changed." } == nil)
        await editor.refreshing?.value
        #expect(await script.loads == ["targets": 1] && store.targets.value != nil)
    }

    // MARK: - Snapshots

    /// Set `TEST_RUNNER_SJEL_SNAPSHOT_DIR` to keep the images.
    @Test static func drawsTheNewCards() async throws {
        let script = FinanceEditScript(proposals: [.success(try FinanceFixtures.proposals)])
        let editor = try FinanceFixtures.editor(script), store = try FinanceFixtures.store(script, editor: editor)
        await store.refresh()
        for tab in FinanceTab.allCases { await editor.load(for: tab) }
        let view = FinanceView(store: store)
        var mapped = Dictionary(uniqueKeysWithValues: FinanceFixtures.companies.map { ($0.name, "shares") })
        mapped["World Index Fund"] = "equity funds"
        let split = [("equity funds", 40.0), ("shares", 40), ("bonds", 20)]
        let states: [(String, FinanceTargets, Set<String>)] = [
            ("complete", try FinanceFixtures.targets(mapped, plan: split), ["equity funds"]),
            ("partly", try FinanceFixtures.targets, []),
            ("no-plan", try FinanceFixtures.targets(mapped, plan: [], missing: 5), []),
            ("no-class", try FinanceFixtures.targets([:], plan: [], missing: 5), []),
        ]
        let holding = try #require(try FinanceFixtures.targets.unmapped.first)
        for scheme in [ColorScheme.light, .dark] {
            for width in TodaySnapshotTests.keepsImages ? [CGFloat(700), 1130, 1500] : [890] {
                for tab in [FinanceTab.overview, .investments, .accounts] {
                    try autoreleasepool { try draw(view.page(tab, width: width), width, scheme, "insight-\(tab.rawValue)-\(Int(width))") }
                }
            }
            for (name, targets, open) in states {
                let card = SjelCard { FinanceTargetsSection(targets: targets, editor: editor, expanded: open) }.padding(SjelSpacing.l)
                try draw(card, 890, scheme, "targets-\(name)")
            }
            try draw(FinanceInstrumentForm(holding: holding, classes: ["bonds", "equity funds", "shares"], editor: editor), 460, scheme, "form-instrument")
            let selected = SjelCard { FinanceWorthHistorySection(history: try! FinanceFixtures.worthHistory, selected: FinanceDay.date("2026-09-30")) }.padding(SjelSpacing.l)
            try draw(selected, 890, scheme, "history-selected")
        }
    }

    private static func draw(_ view: some View, _ width: CGFloat, _ scheme: ColorScheme, _ name: String) throws {
        let label = "\(name)-\(scheme == .dark ? "dark" : "light")"
        let image = try #require(TodaySnapshotTests.render(view, width: width, scheme: scheme))
        #expect(TodaySnapshotTests.colors(in: image) > 5, "\(label) is blank")
        #expect(image.size.width == width, "\(label) is wider than its window")
        try TodaySnapshotTests.save(image, as: label)
    }
}
