import SjelKit
import SwiftUI

/// The payments without a category, largest first. "All payments" also lists the sorted ones, so the owner can correct them.
struct FinanceSortSection: View {
    static let pageSize = 15

    let editor: FinanceEditor
    @Environment(\.financeLayout) private var layout
    @State var search = ""
    @State var showsAll = false
    @State private var limit = pageSize

    private var feed: FinanceFeed<FinancePayments> { showsAll ? editor.allPayments : editor.openPayments }

    var body: some View {
        if let open = editor.openPayments.value {
            Text(open.payments.isEmpty ? "Every payment has a category." : "\(euros(open.unsortedSpending)) of spending has no category yet, in \(sjelCount(open.payments.count, "payment")).")
                .fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: SjelSpacing.m) {
            TextField("Search payments", text: $search, prompt: Text("Search payments")).labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                .accessibilityLabel("Search payments").accessibilityIdentifier("sjel.finance.searchPayments")
            Toggle("All payments", isOn: $showsAll).toggleStyle(.switch).controlSize(.small).fixedSize()
                .help("Also list the payments that have a category")
            Spacer(minLength: 0)
            if feed.isLoading { ProgressView().controlSize(.small).accessibilityLabel("Loading payments") }
        }
        .onChange(of: search) { limit = Self.pageSize }
        .onChange(of: showsAll) {
            limit = Self.pageSize
            if showsAll { Task { await editor.allPayments.refresh(ifOlderThan: FinanceOverviewStore.todayMaxAge) } }
        }
        if let error = feed.error {
            FinanceErrorLine(error: error, hasValue: feed.value != nil, title: "Sort payments", isLoading: feed.isLoading, retry: feed.refresh)
        }
        if let payments = feed.value?.payments { list(payments.filter { $0.matches(search) }) } else if feed.error == nil { FinanceNote("Reading the ledger…") }
    }

    @ViewBuilder private func list(_ payments: [FinancePayments.Payment]) -> some View {
        if payments.isEmpty, !search.isEmpty { FinanceNote("No payment matches “\(search)”.") }
        LazyVStack(spacing: SjelSpacing.s) {
            ForEach(payments.prefix(limit)) { payment in
                Button { editor.sheet = .payment(payment) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.m) {
                        columns(payment)
                        Text(payment.uncategorized ? "Sort…" : "Change…").foregroundStyle(Color.accentColor).frame(minWidth: 62, alignment: .trailing)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).pointerStyle(.link).disabled(editor.isWriting)
                .accessibilityLabel("\(payment.description), \(euros(payment.amountEur)), \(detail(payment))")
                .accessibilityHint("Chooses a category")
            }
        }
        if payments.count > limit {
            HStack(spacing: SjelSpacing.m) {
                Button("Show More") { limit += 50 }
                FinanceNote("\(limit) of \(payments.count) shown")
            }
        }
    }

    /// A wide window has room for the date and the account beside the amount.
    private func columns(_ payment: FinancePayments.Payment) -> some View {
        let amount = euros(payment.amountEur, signed: payment.isIncoming)
        return layout.isWide
            ? FinanceColumns(title: payment.description, subtitle: payment.uncategorized ? nil : FinanceCategory.title(payment.category),
                             cells: [payment.accountTitle, fullDay(payment.date), amount], widths: [220, 160, 160])
            : FinanceColumns(title: payment.description, subtitle: detail(payment), cells: [amount], widths: [105])
    }

    private func detail(_ payment: FinancePayments.Payment) -> String {
        [fullDay(payment.date), payment.accountTitle, payment.uncategorized ? nil : FinanceCategory.title(payment.category)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// One category for a payment, or for every unsorted payment of its merchant.
struct FinanceCategoryForm: View {
    struct Option: Hashable, Identifiable {
        let path: String
        let isNew: Bool
        var id: String { path }
    }

    let payment: FinancePayments.Payment
    let categories: [String]
    let editor: FinanceEditor
    @State private var search: String
    @State private var selection: String?
    @State private var scope: FinanceChange.Scope
    @FocusState private var isSearching: Bool

    init(payment: FinancePayments.Payment, categories: [String], editor: FinanceEditor, search: String = "", selection: String? = nil) {
        self.payment = payment
        self.categories = categories
        self.editor = editor
        _search = State(initialValue: search)
        _selection = State(initialValue: selection ?? (payment.uncategorized ? nil : payment.category))
        // A correction of one payment stays with that payment, unless the owner says otherwise.
        _scope = State(initialValue: payment.uncategorized && payment.sharedMerchant != nil ? .merchant : .one)
    }

    var body: some View {
        FinanceForm(title: payment.description, detail: "\(euros(payment.amountEur)) · \(fullDay(payment.date)) · \(payment.accountTitle)", editor: editor,
                    saveTitle: scope == .merchant ? "Save \(payment.sameMerchant.count) Payments" : "Save", canSave: canSave, save: save) {
            TextField("Search or type a new category", text: $search, prompt: Text("Search or type a new category")).labelsHidden()
                .textFieldStyle(.roundedBorder).focused($isSearching)
                .accessibilityLabel("Search or type a new category").accessibilityIdentifier("sjel.finance.categorySearch")
            let options = Self.options(categories, search: search, isIncoming: payment.isIncoming)
            List(options, selection: $selection) { option in
                Label(option.isNew ? "New category “\(FinanceCategory.title(option.path))”" : FinanceCategory.title(option.path),
                      systemImage: option.isNew ? "plus" : "tag").tag(option.path)
            }
            .listStyle(.bordered).frame(height: 190).accessibilityLabel("Categories")
            .overlay { if options.isEmpty { FinanceNote("Use letters and numbers, with a colon between levels, like Food: Bakery.").padding(SjelSpacing.l) } }
            if let merchant = payment.sharedMerchant { scopes(merchant.capitalized) }
        }
        .onAppear { isSearching = true }
        .onChange(of: search) {
            // Return then saves the first match, which the list highlights.
            let options = Self.options(categories, search: search, isIncoming: payment.isIncoming)
            if !options.contains(where: { $0.path == selection }) { selection = search.isEmpty ? nil : options.first?.path }
        }
    }

    @ViewBuilder private func scopes(_ merchant: String) -> some View {
        Picker("Apply to", selection: $scope) {
            Text("All \(payment.sameMerchant.count) from \(merchant)").tag(FinanceChange.Scope.merchant)
            Text("Only this payment").tag(FinanceChange.Scope.one)
        }
        .pickerStyle(.radioGroup)
        FinanceNote(scope == .merchant
            ? "Sorts \(sjelCount(payment.sameMerchant.count, "payment")) with \(euros(payment.sameMerchant.totalEur)) in total. New imports from \(merchant) get this category too."
            : "Sorts this payment only. New imports from \(merchant) stay unsorted.")
    }

    private var canSave: Bool { selection != nil && (scope == .merchant || selection != payment.category) }

    private func save() async -> String? {
        guard let selection else { return "Choose a category." }
        let title = FinanceCategory.title(selection), merchant = payment.sharedMerchant?.capitalized
        return await editor.save([.category(id: payment.id, category: selection, scope: scope)], effect: .payments) { result in
            let rule = result.addedRules > 0 ? merchant.map { " New imports from \($0) go there too." } ?? "" : ""
            return "Sorted \(sjelCount(result.changedRows, "payment")) into \(title).\(rule)"
        }
    }

    /// The matching categories, those of the payment's direction first. A name that does not exist yet comes last.
    static func options(_ categories: [String], search: String, isIncoming: Bool) -> [Option] {
        let search = search.trimmingCharacters(in: .whitespaces), root = isIncoming ? "income:" : "expenses:"
        let known = categories.filter { !$0.hasSuffix(":uncategorized") }
        let found = known.filter { search.isEmpty || $0.localizedStandardContains(search) || FinanceCategory.title($0).localizedStandardContains(search) }
        var options = (found.filter { $0.hasPrefix(root) } + found.filter { !$0.hasPrefix(root) }).map { Option(path: $0, isNew: false) }
        if !search.isEmpty, let path = FinanceCategory.path(typed: search, isIncoming: isIncoming), !path.hasSuffix(":uncategorized"), !known.contains(path) {
            options.append(Option(path: path, isNew: true))
        }
        return options
    }
}
