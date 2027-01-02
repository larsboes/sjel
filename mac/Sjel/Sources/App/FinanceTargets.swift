import SjelKit
import SwiftUI

/// `finance targets --json`: the securities against the target weights. Percentages stay strings. Nil means unknown.
struct FinanceTargets: Decodable, Equatable, Sendable {
    struct Policy: Decodable, Equatable, Sendable {
        struct Decision: Decodable, Equatable, Sendable {
            let key: String
            let text: String
        }

        let ready: Bool
        /// Decisions that the policy does not hold yet, in the order to make them.
        let missing: [Decision]
        /// Entries that the command cannot use, in its own words.
        let problems: [String]
    }

    struct Class: Decodable, Equatable, Sendable, Identifiable {
        let name: String
        /// False for a class that is held but has no target.
        let inPlan: Bool
        let valueEur: String
        let positions: Int
        let actualPct: String?
        let targetPct: String?
        /// Actual minus target, in percentage points.
        let driftPp: String?
        var id: String { name }
        var title: String { FinanceTargets.title(name) }
    }

    struct Holding: Decodable, Equatable, Sendable, Identifiable {
        let isin: String
        let name: String
        let valueEur: String
        let sharePct: String?
        /// Nil until the owner gives it a class.
        let `class`: String?
        let terPct: String?
        let currency: String?
        var id: String { isin }
    }

    struct CurrencyShare: Decodable, Equatable, Sendable {
        let currency: String
        let valueEur: String
        let sharePct: String?
    }

    struct Cost: Decodable, Equatable, Sendable {
        /// The share of the securities whose cost is known.
        let knownPct: String?
        let knownAnnualEur: String?
        /// Nil unless every cost is known.
        let weightedPct: String?
    }

    struct LargestCompany: Decodable, Equatable, Sendable {
        let name: String
        let exposureEur: String
        let exposurePct: String?
    }

    let asOf: String
    let securitiesEur: String
    let policy: Policy
    let classes: [Class]
    /// The share that would have to move to match the plan. Nil while a holding has no class.
    let driftPp: String?
    let unmappedPct: String?
    /// Largest first.
    let holdings: [Holding]
    let classNames: [String]
    let currencies: [CurrencyShare]
    let currencyKnownPct: String?
    let cost: Cost
    let largestCompany: LargestCompany?

    static func decode(_ data: Data) throws -> FinanceTargets { try FinanceCLI.decoder.decode(FinanceTargets.self, from: data) }

    var unmapped: [Holding] { holdings.filter { $0.class == nil } }
    var hasTargets: Bool { classes.contains { $0.targetPct != nil } }

    static func title(_ name: String) -> String { name.prefix(1).uppercased() + name.dropFirst() }

    /// "+20 points", with the sign that a reader expects.
    static func points(_ drift: String?) -> String {
        guard let drift, let value = Decimal(string: drift) else { return "–" }
        return value == 0 ? "On target" : "\(value > 0 ? "+" : "−")\(PortfolioRisk.trimmed("\(abs(value))")) pp"
    }

    /// The same for VoiceOver.
    static func spokenPoints(_ drift: String?) -> String? {
        guard let drift, let value = Decimal(string: drift) else { return nil }
        return value == 0 ? "on target" : "\(abs(value)) percentage points \(value > 0 ? "above" : "below") the target"
    }

    /// "mixed 60% · USD 30% · unknown 10%".
    /// The spaces inside a part do not break.
    var currencyText: String? {
        guard !currencies.isEmpty else { return nil }
        var parts = currencies.map { "\($0.currency == "mixed" ? "Mixed" : $0.currency)\u{A0}\($0.sharePct.map(PortfolioRisk.short) ?? "–")" }
        if let known = currencyKnownPct.flatMap({ Decimal(string: $0) }), known < 100 { parts.append("unknown\u{A0}\(PortfolioRisk.trimmed("\(100 - known)"))%") }
        return parts.joined(separator: " · ")
    }
}

extension PortfolioRisk {
    /// "20.0" as "20".
    static func trimmed(_ number: String) -> String { number.hasSuffix(".0") ? String(number.dropLast(2)) : number }
}

/// Each class as a bar with a mark at its target. It names what is missing and no amount to buy.
struct FinanceTargetsSection: View {
    let targets: FinanceTargets
    let editor: FinanceEditor
    /// Nil outside the window, as in a test.
    @Environment(SjelNavigator.self) private var navigator: SjelNavigator?
    @State var expanded: Set<String> = []
    @State var showsAllUnmapped = false
    private static let widths: [CGFloat] = [62, 62, 84]
    private static let shownUnmapped = 4

    var body: some View {
        if targets.holdings.isEmpty, targets.classes.isEmpty {
            FinanceNote("No securities yet.")
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                FinanceNote(detail)
            }
            .accessibilityElement(children: .combine)
            if !targets.classes.isEmpty { bars }
            if !targets.unmapped.isEmpty { unmapped }
            facts
        }
        plan
    }

    private var headline: String {
        if let drift = targets.driftPp { return Decimal(string: drift) == 0 ? "Your securities match your plan." : "\(PortfolioRisk.trimmed(drift))% of your securities are off plan." }
        if !targets.unmapped.isEmpty { return "\(sjelCount(targets.unmapped.count, "holding")) \(targets.unmapped.count == 1 ? "has" : "have") no class." }
        return targets.hasTargets ? "Part of your securities has no list of positions." : "No target weights yet."
    }

    private var detail: String {
        let missing = targets.unmappedPct.flatMap { Decimal(string: $0) } ?? 0
        let day = "As of \(fullDay(targets.asOf))."
        guard missing > 0, !targets.classes.isEmpty else { return day }
        return "\(day) \(PortfolioRisk.trimmed("\(missing)"))% of the value has no class, so each class can be larger than shown."
    }

    // MARK: Classes

    private var bars: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            FinanceColumns.header("Class", ["Actual", "Target", "Difference"], widths: Self.widths)
            ForEach(targets.classes) { row($0) }
        }
    }

    private func row(_ item: FinanceTargets.Class) -> some View {
        let isOpen = expanded.contains(item.name)
        let summary = VStack(alignment: .leading, spacing: 5) {
            FinanceColumns(title: item.inPlan || !targets.hasTargets ? item.title : "\(item.title) (not in your plan)",
                           cells: [item.actualPct.map { "\($0)%" } ?? "–", item.targetPct.map(PortfolioRisk.short) ?? "–", FinanceTargets.points(item.driftPp)],
                           widths: Self.widths)
            FinanceTargetBar(actual: chartValue(item.actualPct) ?? 0, target: item.inPlan ? chartValue(item.targetPct) : nil)
        }
        return VStack(alignment: .leading, spacing: SjelSpacing.s) {
            if item.positions == 0 {
                summary.accessibilityElement(children: .ignore).accessibilityLabel(label(item))
            } else {
                Button { withAnimation(.snappy) { expanded.formSymmetricDifference([item.name]) } } label: { summary.contentShape(.rect) }
                    .buttonStyle(.plain).help("Shows the holdings of this class")
                    .accessibilityLabel(label(item)).accessibilityValue(isOpen ? "Expanded" : "Collapsed").accessibilityHint("Shows the holdings")
            }
            if isOpen {
                ForEach(targets.holdings.filter { $0.class == item.name }) { holding($0) }.padding(.leading, SjelSpacing.l)
            }
        }
    }

    private func label(_ item: FinanceTargets.Class) -> String {
        [item.title, item.actualPct.map { "actual \($0) percent" } ?? "actual share unknown", item.targetPct.map { "target \($0) percent" } ?? "no target",
         FinanceTargets.spokenPoints(item.driftPp)].compactMap { $0 }.joined(separator: ", ")
    }

    // MARK: Holdings

    private var unmapped: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            // The headline already says it when no class shows.
            if !targets.classes.isEmpty { FinanceHeading("Without a class") }
            let shown = showsAllUnmapped ? targets.unmapped : Array(targets.unmapped.prefix(Self.shownUnmapped))
            ForEach(shown) { holding($0) }
            if targets.unmapped.count > Self.shownUnmapped {
                Button(showsAllUnmapped ? "Show Fewer" : "Show All \(targets.unmapped.count)") { withAnimation(.snappy) { showsAllUnmapped.toggle() } }.buttonStyle(.sjelLink)
            }
        }
    }

    private func holding(_ item: FinanceTargets.Holding) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
            FinanceColumns(title: item.name, cells: [item.sharePct.map { "\($0)%" } ?? "–", euros(item.valueEur)], widths: [56, 105])
                .accessibilityElement(children: .combine)
            Button(item.class == nil ? "Give a Class…" : "Edit…") { editor.sheet = .instrument(item, classes: targets.classNames) }
                .controlSize(.small).disabled(editor.isWriting)
                .accessibilityLabel(item.class == nil ? "Give \(item.name) a class" : "Edit \(item.name)")
        }
    }

    // MARK: Facts and plan

    private var facts: some View {
        let cost = targets.cost
        let costValue = cost.weightedPct.map { "\($0)% a year" } ?? cost.knownAnnualEur.map { "\(euros($0)) a year" } ?? "Unknown"
        let costLabel = cost.weightedPct != nil ? "Running cost, \(euros(cost.knownAnnualEur))"
            : cost.knownAnnualEur == nil ? "Running cost" : "Running cost, known for \(cost.knownPct.map(PortfolioRisk.short) ?? "a part")"
        return VStack(alignment: .leading, spacing: SjelSpacing.m) {
            Divider()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), alignment: .topLeading)], alignment: .leading, spacing: SjelSpacing.m) {
                fact(targets.largestCompany.map { "\($0.name) \($0.exposurePct.map(PortfolioRisk.short) ?? "")" } ?? "None", "Largest company")
                fact(costValue, costLabel)
                fact(targets.currencyText ?? "Unknown", "Currencies")
            }
        }
    }

    private func fact(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
            Text(label).font(.callout).foregroundStyle(SjelText.secondary)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("\(label): \(value)")
    }

    @ViewBuilder private var plan: some View {
        let policy = targets.policy
        if !policy.missing.isEmpty {
            Divider()
            FinanceHeading(policy.missing.count == 1 ? "One decision is missing in your plan" : "\(policy.missing.count) decisions are missing in your plan")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), alignment: .topLeading)], alignment: .leading, spacing: SjelSpacing.s) {
                ForEach(policy.missing, id: \.key) { item in
                    Label { Text(item.text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "circle.dashed").foregroundStyle(SjelText.secondary) }
                        .accessibilityElement(children: .combine)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
                FinanceNote("Until the plan is complete, Sjel names no amounts.")
                Spacer(minLength: SjelSpacing.s)
                if let navigator { Button("Open Plan") { navigator.open(.web(.investments), asWebPage: true) }.help("Opens the Investments page, where you write the plan") }
            }
        }
        FinanceGapList(texts: policy.problems)
    }
}

/// The share as a bar of the whole, and a mark where the plan wants it.
struct FinanceTargetBar: View {
    let actual: Double
    let target: Double?

    var body: some View {
        GeometryReader { space in
            let width = space.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(FinanceColor.track).frame(height: 10)
                Capsule().fill(FinanceColor.teal).frame(width: actual > 0 ? max(4, width * min(actual, 100) / 100) : 0, height: 10)
                if let target {
                    // The ring keeps the mark readable on the bar and beside it.
                    RoundedRectangle(cornerRadius: 2).fill(.primary).frame(width: 3, height: 18)
                        .padding(.horizontal, 2).background(SjelSurface.card)
                        .offset(x: min(max(0, width * min(target, 100) / 100 - 3.5), width - 7))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 18)
        .accessibilityHidden(true)
    }
}

/// What a security is: its class, and its cost and currency when the owner knows them.
struct FinanceInstrumentForm: View {
    let holding: FinanceTargets.Holding
    let classes: [String]
    let editor: FinanceEditor
    @State private var name: String
    @State private var cost: String
    @State private var currency: String

    init(holding: FinanceTargets.Holding, classes: [String], editor: FinanceEditor) {
        self.holding = holding
        self.classes = classes
        self.editor = editor
        _name = State(initialValue: holding.class ?? "")
        _cost = State(initialValue: holding.terPct ?? "")
        _currency = State(initialValue: holding.currency ?? "")
    }

    var body: some View {
        FinanceForm(title: holding.name, detail: "\(holding.isin). Leave a field empty when you do not know it.", editor: editor,
                    canSave: !changed.isEmpty, save: save) {
            row("Class") {
                TextField("Class", text: $name, prompt: Text("equity")).textFieldStyle(.roundedBorder).frame(width: 190)
            }
            if !classes.isEmpty {
                FinanceFlow {
                    ForEach(classes, id: \.self) { item in
                        Button(FinanceTargets.title(item)) { name = item }.controlSize(.small)
                            .accessibilityAddTraits(item == typedClass ? .isSelected : [])
                    }
                }
            }
            FinanceField(label: "Yearly cost (TER)", text: $cost, unit: "%", prompt: "0.20", width: 190)
            row("Currency") {
                TextField("Currency", text: $currency, prompt: Text("EUR, USD or mixed")).textFieldStyle(.roundedBorder).frame(width: 190)
            }
        }
    }

    private func row(_ label: String, @ViewBuilder field: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
            Text(label).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
            field().labelsHidden().accessibilityLabel(label)
            Color.clear.frame(width: 14, height: 1)
        }
    }

    private var typedClass: String { name.trimmingCharacters(in: .whitespaces).lowercased() }
    private var typedCurrency: String {
        let text = currency.trimmingCharacters(in: .whitespaces)
        return text.lowercased() == "mixed" ? "mixed" : text.uppercased()
    }

    /// The fields with a new value. An emptied field keeps the old one, because the command cannot remove it.
    private var changed: [String] {
        [typedClass != holding.class ?? "" && !typedClass.isEmpty ? "class" : nil, cost != holding.terPct ?? "" && !cost.isEmpty ? "cost" : nil,
         typedCurrency != holding.currency ?? "" && !typedCurrency.isEmpty ? "currency" : nil].compactMap { $0 }
    }

    private func save() async -> String? {
        var reader = FinanceFieldReader()
        let changed = changed
        let ter = changed.contains("cost") ? reader.read(cost, "Yearly cost", places: 3) : nil
        if let error = reader.error { return error }
        let change = FinanceChange.instrument(isin: holding.isin, class: changed.contains("class") ? typedClass : nil, terPct: ter,
                                              currency: changed.contains("currency") ? typedCurrency : nil)
        return await editor.save([change], effect: .instruments) { _ in "Changed \(holding.name)." }
    }
}
