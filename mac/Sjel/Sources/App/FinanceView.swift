import AppKit
import SjelKit
import SwiftUI

/// The tabs of the Finance section. Each fact has one tab. Overview sums them up.
enum FinanceTab: String, CaseIterable, Identifiable {
    case overview, accounts, investments, taxes, spending, plan

    static let storageKey = "sjel.finance.tab"

    var id: Self { self }
    var title: String { rawValue.capitalized }
}

/// The native Finance view on this Mac, and beside it the same finance overview in the web app.
struct FinancePage: View {
    private enum Source: String, CaseIterable {
        case mac = "This Mac"
        case web = "Web"
    }

    let server: URL?
    @AppStorage("finance.source") private var source = Source.mac

    var body: some View {
        if let server {
            Group {
                switch source {
                case .mac: FinanceView()
                case .web: SjelWebScreen(server: server, path: "finance")
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $source) {
                        ForEach(Source.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("sjel.finance.sourcePicker")
                }
            }
        } else {
            FinanceView()
        }
    }
}

/// Shows the finance figures, takes bank files in and lets the owner correct data. It never suggests or places an order.
struct FinanceView: View {
    let store: FinanceStore
    @AppStorage private var tab: FinanceTab
    @State private var width: CGFloat = 890
    @State private var isDropTargeted = false

    init(store: FinanceStore = .shared, defaults: UserDefaults? = nil) {
        self.store = store
        _tab = AppStorage(wrappedValue: .overview, FinanceTab.storageKey, store: defaults)
    }

    var selectedTab: FinanceTab { tab }
    func open(_ tab: FinanceTab) { self.tab = tab }

    var body: some View {
        @Bindable var editor = store.editor
        ScrollView { page(tab, width: width) }
            .id(tab)
            // The page draws to the measured width. Without a fixed minimum, a wide drawing would widen the window.
            .frame(minWidth: 480, maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .safeAreaBar(edge: .top, spacing: 0) { picker }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if let notice = editor.notice { FinanceNoticeBar(notice: notice, editor: editor) }
            }
            .financeDrop(editor, isTargeted: $isDropTargeted)
            .task(id: tab) {
                async let figures: Void = store.refreshIfOld(for: tab)
                await editor.load(for: tab)
                await figures
            }
            .onChange(of: editor.notice) { if let text = editor.notice?.text { AccessibilityNotification.Announcement(text).post() } }
            .sheet(item: $editor.sheet) { sheet in
                FinanceSheetView(sheet: sheet, editor: editor) {
                    editor.sheet = nil
                    tab = .spending
                }
            }
            .fileImporter(isPresented: $editor.isChoosingFiles, allowedContentTypes: [.commaSeparatedText, .pdf, .plainText], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): Task { await editor.add(urls) }
                case .failure(let error): NSApp.presentError(error)
                }
            }
            .toolbar {
                ToolbarItem {
                    Button("Add Files", systemImage: "plus") { editor.isChoosingFiles = true }
                        .keyboardShortcut("o").disabled(editor.isWriting)
                        .help("Choose bank files to import, or drop them on this page")
                        .accessibilityIdentifier("sjel.finance.addFiles")
                }
                ToolbarItem {
                    Button("Recent Changes", systemImage: "clock.arrow.circlepath") { editor.sheet = .history }
                        .help("List the saved changes and undo the newest one")
                        .accessibilityIdentifier("sjel.finance.history")
                }
                ToolbarItem {
                    Button("Open Overview in Rex", systemImage: "terminal") {
                        do { try RexPane.open(FinanceOverviewStore.terminalCommand) }
                        catch { NSApp.presentError(error) }
                    }
                    .help("Open the full finance overview in a Rex pane")
                    .accessibilityIdentifier("sjel.finance.terminal")
                }
                ToolbarItem {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                        .disabled(store.isLoading)
                        .help("Read the ledger again")
                        .accessibilityIdentifier("sjel.finance.refresh")
                }
            }
    }

    private func refresh() async {
        async let figures: Void = store.refresh()
        await store.editor.load(for: tab, maxAge: 0)
        await figures
    }

    var picker: some View {
        Picker("Finance tab", selection: $tab) {
            ForEach(FinanceTab.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
        .frame(maxWidth: 620)
        .padding(.horizontal, SjelSpacing.l).padding(.vertical, SjelSpacing.s)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("sjel.finance.tab")
    }

    /// One tab without the loader and the scroll view, so a snapshot test draws all of it.
    func page(_ tab: FinanceTab, width: CGFloat) -> some View {
        let layout = FinanceLayout(width: width)
        return Group {
            switch tab {
            case .overview: FinanceOverviewTab(store: store, open: open)
            case .accounts: FinanceAccountsTab(store: store)
            case .investments: FinanceInvestmentsTab(store: store)
            case .taxes: FinanceTaxesTab(store: store)
            case .spending: FinanceSpendingTab(store: store)
            case .plan: FinancePlanTab(plan: store.plan, guide: store.guide, editor: store.editor)
            }
        }
        .environment(\.financeLayout, layout)
        .padding(SjelSpacing.l)
        .frame(maxWidth: FinanceLayout.maxWidth)
        .frame(maxWidth: .infinity)
    }
}

/// How a tab uses the width of the window.
struct FinanceLayout: Equatable {
    static let maxWidth: CGFloat = 1400

    let columns: Int
    /// The width inside a card that spans the page.
    let cardWidth: CGFloat

    /// Tables that span the page spread their columns, so an amount stays near its name.
    var isWide: Bool { cardWidth > 1000 }

    init(width: CGFloat) {
        columns = width < 800 ? 1 : 2
        cardWidth = max(0, min(width, Self.maxWidth) - 4 * SjelSpacing.l)
    }
}

extension EnvironmentValues {
    @Entry var financeLayout = FinanceLayout(width: 890)
}

/// Two equal columns of cards, or one below the other in a narrow window.
struct FinanceTwoColumns<Left: View, Right: View>: View {
    @Environment(\.financeLayout) private var layout
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right

    var body: some View {
        let arrangement = layout.columns > 1 ? AnyLayout(HStackLayout(alignment: .top, spacing: SjelSpacing.l))
                                             : AnyLayout(VStackLayout(alignment: .leading, spacing: SjelSpacing.l))
        arrangement {
            VStack(spacing: SjelSpacing.l) { left }.frame(maxWidth: .infinity)
            VStack(spacing: SjelSpacing.l) { right }.frame(maxWidth: .infinity)
        }
    }
}

/// One section: a title, then the content of its feed, or why there is none.
struct FinanceCardFrame<Content: View>: View {
    private let title: String
    private let isLoading: Bool
    private let error: FinanceCLIError?
    private let hasValue: Bool
    private let retry: (() async -> Void)?
    private let content: Content?

    init<Value>(_ title: String, feed: FinanceFeed<Value>, retry: @escaping () async -> Void, @ViewBuilder content: (Value) -> Content) {
        self.title = title
        isLoading = feed.isLoading
        error = feed.error
        hasValue = feed.value != nil
        self.retry = retry
        self.content = feed.value.map(content)
    }

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        isLoading = false
        error = nil
        hasValue = true
        retry = nil
        self.content = content()
    }

    var body: some View {
        SjelCard {
            HStack {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if isLoading { ProgressView().controlSize(.small).accessibilityLabel("Loading \(title)") }
            }
            if let error {
                FinanceErrorLine(error: error, hasValue: hasValue, title: title, isLoading: isLoading, retry: retry)
            }
            if let content { content } else if error == nil { FinanceNote("Reading the ledger…") }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

struct FinanceErrorLine: View {
    let error: FinanceCLIError
    /// True when the last good value still shows.
    let hasValue: Bool
    let title: String
    let isLoading: Bool
    let retry: (() async -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Label {
                Text(hasValue ? "Last refresh failed: \(error.message)" : error.message)
                    .foregroundStyle(SjelText.secondary).textSelection(.enabled)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let retry {
                Button("Retry") { Task { await retry() } }.buttonStyle(.sjelLink).disabled(isLoading)
                    .accessibilityLabel("Retry \(title)")
            }
        }
    }
}

/// A heading inside a card.
struct FinanceHeading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).fontWeight(.semibold).accessibilityAddTraits(.isHeader) }
}

struct FinanceIncompletePill: View {
    var body: some View { SjelStatusPill(text: "Incomplete", systemImage: "exclamationmark.triangle.fill", tint: .orange) }
}

struct FinanceNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.callout).foregroundStyle(SjelText.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// An amount and what it is, as on the Today health card.
struct FinanceMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.semibold).monospacedDigit())
            Text(label).font(.callout).foregroundStyle(SjelText.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(value)")
    }
}

/// A line whose first cell takes the free width. The other cells are right-aligned columns of a fixed width.
struct FinanceColumns: View {
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    let title: String
    var subtitle: String?
    let cells: [String]
    let widths: [CGFloat]

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(2)
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(SjelText.secondary).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(Array(zip(cells, widths).enumerated()), id: \.offset) { _, cell in
                // A long amount widens its column. It is never cut or drawn smaller than the others.
                Text(cell.0).monospacedDigit().fixedSize()
                    .frame(minWidth: cell.1 * scale, alignment: .trailing)
            }
        }
    }

    static func header(_ title: String, _ cells: [String], widths: [CGFloat]) -> some View {
        FinanceColumns(title: title, cells: cells, widths: widths)
            .font(.callout).foregroundStyle(SjelText.secondary).accessibilityHidden(true)
    }
}

/// Small figures with their labels, in as many columns as fit.
struct FinancePairs: View {
    let pairs: [(label: String, value: String)]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .topLeading)], alignment: .leading, spacing: SjelSpacing.s) {
            ForEach(pairs, id: \.label) { pair in
                VStack(alignment: .leading, spacing: 1) {
                    Text(pair.value).monospacedDigit()
                    Text(pair.label).font(.callout).foregroundStyle(SjelText.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(pair.label), \(pair.value)")
            }
        }
    }
}

/// What the command could not find out, in its own words.
struct FinanceGapList: View {
    let texts: [String]

    var body: some View {
        if !texts.isEmpty {
            VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
                    Label { Text(text) } icon: { Image(systemName: "questionmark.circle").foregroundStyle(.orange) }
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private let unknown = "Unknown"
func euros(_ amount: String?, signed: Bool = false) -> String { amount.map { FinanceFormat.euros($0, signed: signed) } ?? unknown }
func percent(_ value: String?) -> String { value.map { "\($0)%" } ?? "–" }
func fullDay(_ key: String) -> String { FinanceFormat.day(key, .dateTime.day().month(.abbreviated).year()) }
