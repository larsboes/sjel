import SjelKit
import SwiftUI

/// The one-line list style of Apps & Security. A row opens the inspector.
extension AppInventoryView {
    /// One item on one line. A second click closes the inspector.
    func inspectorRow<Trailing: View>(
        _ title: String, detail: String, systemImage: String, tint: Color, isSelected: Bool,
        action: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) -> some View {
        Button(action: action) {
            HStack(spacing: SjelSpacing.s) {
                TodayRow(title, detail: detail.replacing("\n", with: " "), systemImage: systemImage, tint: tint)
                trailing().fixedSize()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(SjelText.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, SjelSpacing.xs)
            .padding(.horizontal, SjelSpacing.s)
            .background(isSelected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
            .padding(.horizontal, -SjelSpacing.s)
        }
        .buttonStyle(.plain)
        .accessibilityHint(isSelected ? "Closes the inspector" : "Shows the details and the actions in the inspector")
    }

    func rowCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        SjelCard {
            LazyVStack(alignment: .leading, spacing: SjelSpacing.xs) { content() }
        }
    }

    /// A card with a heading above its rows.
    func rowCard<Content: View>(_ heading: String, @ViewBuilder content: () -> Content) -> some View {
        rowCard {
            Text(heading).font(.subheadline.weight(.semibold)).foregroundStyle(SjelText.secondary)
            content()
        }
    }

    /// The version at the end of a row, with the update if there is one.
    func versionText(_ installed: String, latest: String?) -> some View {
        Text(latest.map { "\(installed) → \($0)" } ?? installed).font(.callout.monospacedDigit()).foregroundStyle(SjelText.secondary)
    }

    /// A tab with a fixed header over its scrolling list.
    func sectionPage<Header: View, Content: View>(_ header: Header, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            header
            ScrollView { sectionList(content) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    func sectionList<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) { content() }
            .padding(.horizontal, SjelSpacing.l)
            .padding(.bottom, SjelSpacing.l)
    }

    /// The title of a tab and its controls. The controls go below the title when the column is narrow.
    func sectionHeader<Controls: View>(_ title: String, detail: String, @ViewBuilder controls: () -> Controls) -> some View {
        let text = VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(SjelText.secondary)
        }
        let buttons = HStack(spacing: SjelSpacing.s) { controls() }
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top) {
                text.lineLimit(1)
                Spacer()
                buttons
            }
            VStack(alignment: .leading, spacing: SjelSpacing.s) {
                text
                FinanceFlow(spacing: SjelSpacing.s) { controls() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, SjelSpacing.l)
        .padding(.top, SjelSpacing.m)
    }

    /// The less used actions of a tab.
    func moreMenu<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Menu("More", systemImage: "ellipsis") { content() }
            .labelStyle(.iconOnly)
            .help("More actions")
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.glass)
            .fixedSize()
    }

    /// Filter chips in one line that scrolls when the column is narrow.
    func chipRow<Chips: View>(@ViewBuilder chips: () -> Chips) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) { chips() }
            }
            .padding(.horizontal, SjelSpacing.l)
            .padding(.vertical, 2)
        }
    }

    /// One line above a list. Only the icon carries the colour.
    func noticeLine<Buttons: View>(_ text: String, systemImage: String, tint: Color,
                                   @ViewBuilder buttons: () -> Buttons = { EmptyView() }) -> some View {
        lineWithButtons {
            StatusLabel(text, systemImage: systemImage, tint: tint)
        } buttons: {
            buttons()
        }
        .font(.callout)
    }

    /// A text with small buttons beside it, or below it when the column is narrow.
    func lineWithButtons<Line: View, Buttons: View>(@ViewBuilder line: () -> Line, @ViewBuilder buttons: () -> Buttons) -> some View {
        let controls = HStack(spacing: 6) { buttons() }.controlSize(.small).fixedSize()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: SjelSpacing.s) {
                line().lineLimit(1)
                Spacer(minLength: SjelSpacing.s)
                controls
            }
            VStack(alignment: .leading, spacing: 6) {
                line().fixedSize(horizontal: false, vertical: true)
                controls
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The results of the last action and its error.
    @ViewBuilder
    var actionNotices: some View {
        bannerNotice
        if let securityError { noticeLine(securityError, systemImage: "exclamationmark.triangle.fill", tint: .red) }
    }

    /// The result of the last action, until it is dismissed.
    @ViewBuilder
    var bannerNotice: some View {
        if let remediationBanner {
            noticeLine(remediationBanner, systemImage: "checkmark.circle.fill", tint: .green) {
                Button("Dismiss") { self.remediationBanner = nil }.buttonStyle(.borderless)
            }
        }
    }

    /// Buttons side by side, or stacked when the inspector is too narrow.
    func inspectorActions<Buttons: View>(@ViewBuilder buttons: () -> Buttons) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SjelSpacing.s) { buttons() }
            VStack(alignment: .leading, spacing: SjelSpacing.s) { buttons() }
        }
        .buttonStyle(.glass)
        .controlSize(.small)
    }

    func emptyList(_ title: String, _ systemImage: String, _ description: String) -> some View {
        ContentUnavailableView(title, systemImage: systemImage, description: Text(description))
            .frame(maxWidth: .infinity, minHeight: 280)
    }

    var noSearchMatches: some View { ContentUnavailableView.search(text: search).frame(maxWidth: .infinity, minHeight: 280) }

    func loadingList(_ text: String) -> some View { ProgressView(text).frame(maxWidth: .infinity, minHeight: 280) }

    func matchesSearch(_ fields: String...) -> Bool {
        search.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(search) }
    }
}

/// A status in the text colour. Only the icon carries the status colour, because coloured text is hard to read.
struct StatusLabel: View {
    let text: String
    let systemImage: String
    let tint: Color

    init(_ text: String, systemImage: String = "exclamationmark.triangle", tint: Color) {
        self.text = text
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        Label {
            Text(text).textSelection(.enabled)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(tint)
        }
    }
}

/// Follows the row of a project, technology or target route. The inspector has live actions, so it closes when a filter
/// or the search hides the row. A link to a hidden row changes the filter instead.
struct RouteRow: Equatable {
    enum Visibility { case unknown, shown, hidden }
    enum Step { case none, reveal, close }

    let route: SjelRoute
    /// `unknown` before the data loads, and for an item that the data does not have.
    let visibility: Visibility

    /// `seen` is the route whose row was in the list. It changes with the route.
    func step(seen: inout SjelRoute?) -> Step {
        if seen != route { seen = nil }
        switch visibility {
        case .unknown: return .none
        case .shown:
            seen = route
            return .none
        case .hidden: return seen == nil ? .reveal : .close
        }
    }
}

/// An item in the inspector that has no `sjel://` link, so the view keeps the choice.
enum InspectedItem: Equatable {
    /// A digest item, by `stableID`.
    case finding(String)
    case posture(SecurityPostureItem.ID)
    case event(AutopilotStatus.Event.ID)
    case app(InstalledAppItem.ID)
    case brew(BrewPackageItem.ID)
    case global(GlobalPackageItem.ID)
    case agent(LaunchAgentItem.ID)
    case cleanup(CleanupEntry)
    case radar(ToolingRadarItem.ID)
    case feed(FeedTriageRadarItem.ID)
    case storage(StorageLocationItem.ID)
    case repository(StarList.Repository.ID)

    var tab: AppInventoryView.Tab {
        switch self {
        case .finding, .posture: .security
        case .event: .projects
        case .app: .apps
        case .brew, .global: .brew
        case .agent: .agents
        case .cleanup: .cleanup
        case .radar, .feed: .radar
        case .storage: .storage
        case .repository: .stack
        }
    }
}

extension AppInventoryView {
    /// The item to mark in the lists. It filters a whole list, so read it once per list and not once per row.
    var markedItem: InspectedItem? { navigator.current.isDetail ? nil : shownInspected }

    /// The project or target route to mark in the lists. Read it once per list, like `markedItem`.
    var markedRoute: SjelRoute? { visibility(of: navigator.current) == .hidden ? nil : navigator.current }

    /// The chosen item, while its row can be in the list. A hidden row must not keep live actions.
    var shownInspected: InspectedItem? {
        guard let inspected, inspected.tab == tab, !isHidden(inspected) else { return nil }
        return inspected
    }

    /// True when the data still has the item but the filter or the search leaves it out.
    /// A finding or an event that the data no longer has is not hidden: the inspector says so.
    /// An installed item that is gone closes the inspector with its row.
    func isHidden(_ item: InspectedItem) -> Bool {
        let security = snapshot.security
        return switch item {
        case .finding(let id):
            securityFilter != .actionNeeded
                || security?.digest?.items.contains { $0.stableID == id } == true && !shownDigestItems.contains { $0.stableID == id }
        case .posture(let id):
            securityFilter != .posture
                || security?.postureItems.contains { $0.id == id } == true && !shownPosture.contains { $0.id == id }
        case .event(let id):
            autopilot?.events.contains { $0.id == id } == true && !autopilotEvents.contains { $0.id == id }
        case .app(let id): !shownApps.contains { $0.id == id }
        case .brew(let id): !shownBrewPackages.contains { $0.id == id }
        case .global(let id): !shownGlobalPackages.contains { $0.id == id }
        case .agent(let id): !shownAgents.contains { $0.id == id }
        case .cleanup(let entry): !isListed(entry)
        case .radar(let id): !shownRadarItems.contains { $0.id == id }
        case .feed(let id): !shownDiscoveries.contains { $0.id == id }
        case .storage(let id): !isStorageShown(id)
        // A filter only dims the other repositories, so each one stays in the map.
        case .repository: !usesStarData
        }
    }

    /// Opens a project or a target as a route, so Back returns here. A second click closes it.
    func toggle(_ route: SjelRoute) {
        inspected = nil
        navigator.open(navigator.current == route ? route.page : route)
    }

    /// Whether the filters and the search leave the row of a project, technology or target route in its list.
    func visibility(of route: SjelRoute) -> RouteRow.Visibility {
        switch route {
        case .project(let name):
            guard projectsOverview?.projects.contains(where: { $0.name == name }) == true else { return .unknown }
            return shownProjects.contains { $0.name == name } ? .shown : .hidden
        case .technology(let name):
            guard let technology = stack?.technology(name) else { return .unknown }
            return technology.matches(search) ? .shown : .hidden
        case .securityTarget(let name):
            guard snapshot.security?.filter(listing: name) != nil else { return .unknown }
            return shownDigestItems.contains { $0.target == name } || shownTargets.contains { $0.name == name } ? .shown : .hidden
        default: return .unknown
        }
    }

    func follow(_ row: RouteRow) {
        switch row.step(seen: &seenRoute) {
        case .none: break
        case .close: navigator.open(row.route.page)
        case .reveal:
            search = ""
            if case .securityTarget(let name) = row.route, let filter = snapshot.security?.filter(listing: name) { securityFilter = filter }
            if case .project = row.route {
                selectedProjectGroup = "All"
                projectsOnlyWithUpdates = false
            }
        }
    }

    /// Shows the item in the inspector, or closes the inspector when it already shows the item.
    func inspect(_ item: InspectedItem) {
        let close = markedItem == item
        // A detail route would cover the item.
        if navigator.current.isDetail { navigator.open(navigator.current.page) }
        inspected = close ? nil : item
    }
}
