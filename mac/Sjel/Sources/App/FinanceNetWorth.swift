import Foundation
import Observation

/// `finance networth --detail --json`. Amounts and percentages stay strings, as the CLI writes them. Nil means unknown.
struct NetWorth: Decodable, Equatable, Sendable {
    struct KindTotal: Decodable, Equatable, Sendable {
        let kind: String
        let totalEur: String
        let sharePct: String?
    }

    struct Account: Decodable, Equatable, Sendable, Identifiable {
        enum State: Equatable { case current, stale, missing }

        let id: String
        let name: String
        let kind: String
        let valueEur: String?
        let asOf: String?
        let daysOld: Int?
        let source: String
        let stale: Bool
        /// Nil when the accounts file or the command does not name it.
        let institution: String?

        var state: State { valueEur == nil ? .missing : stale ? .stale : .current }
    }

    struct Gap: Decodable, Equatable, Sendable {
        let account: String
        let reason: String
        let text: String
    }

    struct Company: Decodable, Equatable, Sendable {
        let name: String
        let valueEur: String?
        let sharePct: String?
        let gainEur: String?
        let positions: Int
    }

    struct Position: Decodable, Equatable, Sendable {
        let name: String
        let isin: String
        let account: String
        let company: String
        let valueEur: String?
        let gainEur: String?
        let sharePct: String?
    }

    let asOf: String
    let complete: Bool
    let totalEur: String
    let assetsEur: String
    /// Negative or zero.
    let debtsEur: String
    /// The absolute path of the sale plan file.
    let salePlan: String?
    let byKind: [KindTotal]
    let accounts: [Account]
    let gaps: [Gap]
    let companies: [Company]
    let positions: [Position]

    static func decode(_ data: Data) throws -> NetWorth { try FinanceCLI.decoder.decode(NetWorth.self, from: data) }

    /// Two companies can share a name: the CLI keeps ISINs without a company entry apart. The amounts then tell them apart.
    func positions(of company: Company) -> [Position] {
        let named = positions.filter { $0.company == company.name }
        guard named.count != company.positions, company.positions == 1 else { return named }
        return named.filter { $0.valueEur == company.valueEur && $0.gainEur == company.gainEur }
    }

    /// Accounts of one institution together, in the order of the accounts file. Those without one come last.
    var accountGroups: [(institution: String?, accounts: [Account])] {
        var groups: [(institution: String?, accounts: [Account])] = []
        for account in accounts {
            if let index = groups.firstIndex(where: { $0.institution == account.institution }) { groups[index].accounts.append(account) }
            else { groups.append((account.institution, [account])) }
        }
        return groups.filter { $0.institution != nil } + groups.filter { $0.institution == nil }
    }

    func accountName(_ id: String) -> String { accounts.first { $0.id == id }?.name ?? id }

    /// Not "Debts": that total follows the sign of each balance, so an overdraft counts there and a card credit does not.
    static func kindName(_ kind: String) -> String { kind == "debt" ? "Debt accounts" : kind.capitalized }
}

/// `finance sale-plan <file> --json`: the scenarios in the order of the file.
struct SalePlan: Equatable, Sendable {
    struct Year: Decodable, Equatable, Sendable {
        let institution: String
        let year: Int
        let base: String
        let used: String
        let tax: String
        let stockLoss: String
        let otherLoss: String
    }

    struct Result: Decodable, Equatable, Sendable {
        let proceeds: String
        let withheld: String
        let afterReturn: String
        let transferFirst: [String]
        let notSold: [String]
        let years: [Year]

        /// Share losses carry over inside a bank, so only the last year of each bank counts.
        var shareLossesLeft: Decimal {
            Dictionary(grouping: years, by: \.institution).values
                .compactMap { $0.max { $0.year < $1.year } }
                .reduce(0) { $0 + (Decimal(string: $1.stockLoss) ?? 0) }
        }
    }

    struct Scenario: Equatable, Sendable, Identifiable {
        let name: String
        let result: Result
        var id: String { name }
    }

    let scenarios: [Scenario]

    static func decode(_ data: Data) throws -> SalePlan {
        let results = try FinanceCLI.decoder.decode([String: Result].self, from: data)
        return SalePlan(scenarios: topLevelKeys(data).compactMap { name in results[name].map { Scenario(name: name, result: $0) } })
    }

    /// The keys of a valid JSON object in file order, which `JSONDecoder` drops.
    private static func topLevelKeys(_ data: Data) -> [String] {
        var keys: [String] = []
        var depth = 0
        var start: Data.Index?
        var escaped = false
        var last: String?
        for index in data.indices {
            let byte = data[index]
            if let open = start {
                if escaped { escaped = false; continue }
                if byte == UInt8(ascii: "\\") { escaped = true }
                if byte == UInt8(ascii: "\"") {
                    if depth == 1 { last = try? JSONDecoder().decode(String.self, from: data[open...index]) }
                    start = nil
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): start = index
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
            case UInt8(ascii: ":") where depth == 1: if let last { keys.append(last) }
            default: break
            }
        }
        return keys
    }
}

/// The commands behind the Finance page. Each has its own error, so one failure leaves the others visible.
@MainActor @Observable
final class FinanceStore {
    typealias LoadPlan = @Sendable (_ path: String) async -> Result<SalePlan, FinanceCLIError>

    static let shared = FinanceStore(
        overview: .shared,
        netWorth: FinanceFeed { await FinanceCLI.load(["networth", "--detail", "--json"], decode: NetWorth.decode) },
        taxYear: FinanceFeed { await FinanceCLI.load(["tax-year", "--json"], decode: TaxYear.decode) },
        risk: FinanceFeed { await FinanceCLI.load(["risk", "--json"], decode: PortfolioRisk.decode) },
        plan: FinanceFeed { await FinanceCLI.load(["plan", "--json"], decode: FinancePlan.decode) },
        guide: FinanceFeed { await FinanceCLI.load(["guide", "--json"], decode: FinanceGuide.decode) },
        flows: FinanceFeed { await FinanceCLI.load(["flows", "--json"], decode: FinanceFlows.decode) },
        targets: FinanceFeed { await FinanceCLI.load(["targets", "--json"], decode: FinanceTargets.decode) },
        worthHistory: FinanceFeed { await FinanceCLI.load(["worth-history", "--json"], decode: FinanceWorthHistory.decode) },
        sources: FinanceFeed { await FinanceCLI.load(["sources", "--json"], decode: FinanceSources.decode) },
        loadPlan: { path in await FinanceCLI.load(["sale-plan", path, "--json"], decode: SalePlan.decode) },
        editor: FinanceEditor(client: .live)
    )

    let overview: FinanceOverviewStore
    let netWorth: FinanceFeed<NetWorth>
    let taxYear: FinanceFeed<TaxYear>
    let risk: FinanceFeed<PortfolioRisk>
    /// The account map and the decisions, not the sale plan.
    let plan: FinanceFeed<FinancePlan>
    /// The rules with live prices.
    let guide: FinanceFeed<FinanceGuide>
    let flows: FinanceFeed<FinanceFlows>
    /// The securities against the target weights.
    let targets: FinanceFeed<FinanceTargets>
    let worthHistory: FinanceFeed<FinanceWorthHistory>
    /// How each account gets its data.
    let sources: FinanceFeed<FinanceSources>
    /// Nil until net worth names a sale plan.
    private(set) var salePlan: FinanceFeed<SalePlan>?
    /// The changes of the owner and the file intake.
    let editor: FinanceEditor

    private var planPath: String?
    /// Taxes needs the sale plan, also when another tab already started the net worth run.
    @ObservationIgnored private var wantsSalePlan = false
    private let loadPlan: LoadPlan

    init(overview: FinanceOverviewStore, netWorth: FinanceFeed<NetWorth>, taxYear: FinanceFeed<TaxYear>,
         risk: FinanceFeed<PortfolioRisk>, plan: FinanceFeed<FinancePlan>, guide: FinanceFeed<FinanceGuide>, flows: FinanceFeed<FinanceFlows>,
         targets: FinanceFeed<FinanceTargets> = .unavailable, worthHistory: FinanceFeed<FinanceWorthHistory> = .unavailable,
         sources: FinanceFeed<FinanceSources> = .unavailable,
         loadPlan: @escaping LoadPlan, editor: FinanceEditor = FinanceEditor(client: .unavailable)) {
        self.overview = overview
        self.netWorth = netWorth
        self.taxYear = taxYear
        self.risk = risk
        self.plan = plan
        self.guide = guide
        self.flows = flows
        self.targets = targets
        self.worthHistory = worthHistory
        self.sources = sources
        self.loadPlan = loadPlan
        self.editor = editor
        editor.refreshStore = { [weak self] in await self?.refresh(after: $0) }
    }

    var isLoading: Bool {
        overview.isLoading || netWorth.isLoading || taxYear.isLoading || risk.isLoading || plan.isLoading || guide.isLoading || flows.isLoading
            || targets.isLoading || worthHistory.isLoading || sources.isLoading || salePlan?.isLoading == true
    }

    func refresh() async {
        async let spending: Void = overview.refresh()
        async let tax: Void = taxYear.refresh()
        async let risks: Void = risk.refresh()
        async let decisions: Void = plan.refresh()
        async let rules: Void = guide.refresh()
        async let money: Void = flows.refresh()
        async let split: Void = targets.refresh()
        async let line: Void = worthHistory.refresh()
        async let ages: Void = sources.refresh()
        await refreshNetWorth()
        _ = await (spending, tax, risks, decisions, rules, money, split, line, ages)
    }

    /// Reads again only what a change affects.
    func refresh(after effect: FinanceEffect) async {
        switch effect {
        case .payments:
            // The account map counts payments by category, and the tax year reads the interest.
            overview.markOutdated(); flows.markOutdated(); plan.markOutdated(); taxYear.markOutdated()
            async let spending: Void = overview.refresh()
            async let money: Void = flows.refresh()
            async let decisions: Void = plan.refresh()
            async let tax: Void = taxYear.refresh()
            _ = await (spending, money, decisions, tax)
        case .rules:
            guide.markOutdated()
            await guide.refresh()
        case .instruments:
            targets.markOutdated()
            await targets.refresh()
        case .accounts:
            netWorth.markOutdated(); risk.markOutdated(); plan.markOutdated(); guide.markOutdated()
            targets.markOutdated(); worthHistory.markOutdated(); sources.markOutdated()
            async let split: Void = targets.refresh()
            async let line: Void = worthHistory.refresh()
            async let ages: Void = sources.refresh()
            async let risks: Void = risk.refresh()
            async let decisions: Void = plan.refresh()
            async let rules: Void = guide.refresh()
            await refreshNetWorth()
            _ = await (risks, decisions, rules, split, line, ages)
        case .everything:
            overview.markOutdated(); netWorth.markOutdated(); taxYear.markOutdated(); risk.markOutdated()
            plan.markOutdated(); guide.markOutdated(); flows.markOutdated(); salePlan?.markOutdated()
            targets.markOutdated(); worthHistory.markOutdated(); sources.markOutdated()
            await refresh()
        }
    }

    /// Runs when the page opens (full refresh of all stale feeds).
    func refreshIfOld() async {
        let maxAge = FinanceOverviewStore.todayMaxAge
        async let spending: Void = overview.refreshIfOld()
        async let tax: Void = taxYear.refresh(ifOlderThan: maxAge)
        async let risks: Void = risk.refresh(ifOlderThan: maxAge)
        async let decisions: Void = plan.refresh(ifOlderThan: maxAge)
        async let rules: Void = guide.refresh(ifOlderThan: maxAge)
        async let money: Void = flows.refresh(ifOlderThan: maxAge)
        async let split: Void = targets.refresh(ifOlderThan: maxAge)
        async let line: Void = worthHistory.refresh(ifOlderThan: maxAge)
        async let ages: Void = sources.refresh(ifOlderThan: maxAge)
        if netWorth.isOlder(than: maxAge) { await refreshNetWorth() }
        _ = await (spending, tax, risks, decisions, rules, money, split, line, ages)
    }

    /// Refreshes only `overview` and the stale feeds shown by `tab`, avoiding a full 8-process burst on open.
    func refreshIfOld(for tab: FinanceTab) async {
        let maxAge = FinanceOverviewStore.todayMaxAge
        async let spending: Void = overview.refreshIfOld()
        switch tab {
        case .overview:
            async let tax: Void = taxYear.refresh(ifOlderThan: maxAge)
            async let risks: Void = risk.refresh(ifOlderThan: maxAge)
            async let decisions: Void = plan.refresh(ifOlderThan: maxAge)
            async let rules: Void = guide.refresh(ifOlderThan: maxAge)
            async let worth: Void = refreshNetWorthIfOld(maxAge: maxAge, includeSalePlan: false)
            async let split: Void = targets.refresh(ifOlderThan: maxAge)
            async let line: Void = worthHistory.refresh(ifOlderThan: maxAge)
            _ = await (spending, tax, risks, decisions, rules, worth, split, line)
        case .accounts:
            async let decisions: Void = plan.refresh(ifOlderThan: maxAge)
            async let worth: Void = refreshNetWorthIfOld(maxAge: maxAge, includeSalePlan: false)
            async let ages: Void = sources.refresh(ifOlderThan: maxAge)
            _ = await (spending, decisions, worth, ages)
        case .investments:
            async let risks: Void = risk.refresh(ifOlderThan: maxAge)
            async let rules: Void = guide.refresh(ifOlderThan: maxAge)
            async let worth: Void = refreshNetWorthIfOld(maxAge: maxAge, includeSalePlan: false)
            async let split: Void = targets.refresh(ifOlderThan: maxAge)
            _ = await (spending, risks, rules, worth, split)
        case .taxes:
            async let tax: Void = taxYear.refresh(ifOlderThan: maxAge)
            async let worth: Void = refreshNetWorthIfOld(maxAge: maxAge, includeSalePlan: true)
            _ = await (spending, tax, worth)
        case .spending:
            async let money: Void = flows.refresh(ifOlderThan: maxAge)
            _ = await (spending, money)
        case .plan:
            async let decisions: Void = plan.refresh(ifOlderThan: maxAge)
            async let rules: Void = guide.refresh(ifOlderThan: maxAge)
            _ = await (spending, decisions, rules)
        }
    }

    private func refreshNetWorthIfOld(maxAge: TimeInterval, includeSalePlan: Bool) async {
        if includeSalePlan { wantsSalePlan = true }
        if netWorth.isOlder(than: maxAge) {
            await netWorth.refresh()
        }
        syncSalePlanFeed()
        if wantsSalePlan, let salePlan, salePlan.isOlder(than: maxAge) {
            await salePlan.refresh()
        }
    }

    private func syncSalePlanFeed() {
        let path = netWorth.value?.salePlan
        if path != planPath {
            planPath = path
            // A new feed, so the page never shows the figures of another plan.
            salePlan = path.map { path in FinanceFeed { [loadPlan] in await loadPlan(path) } }
        }
    }

    /// Loads net worth, then the sale plan it names. After a failure the last known plan loads again.
    func refreshNetWorth() async {
        await netWorth.refresh()
        syncSalePlanFeed()
        await salePlan?.refresh()
    }
}
