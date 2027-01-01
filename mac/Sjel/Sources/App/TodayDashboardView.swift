import PhotoReviewKit
import SoundscapeKit
import SwiftUI
import HomelabKit
import RoomsKit
import SjelKit

struct TodayDashboardView: View {
    @Environment(\.openSettings) private var openSettings
    @Bindable var soundscape: SoundscapePlayer
    /// Its history is the night log, merged across devices by `SjelSync`.
    let sleep: SleepCycleController
    @Bindable var sony: SonyHeadphonesController
    @Bindable var updater: AppUpdateChecker
    let onSelectTool: (SjelTool) -> Void
    let onOpenSleep: () -> Void
    let onOpenMusicQueue: () -> Void
    let onOpenActions: () -> Void
    let onOpenWeeklySweep: () -> Void
    let onPopOutSoundscape: () -> Void
    var finance = FinanceOverviewStore.shared
    var trips = TripModel.shared
    var cardStore: CardSpecStore? = nil
    var actions: SjelActionRegistry? = nil
    @State private var extensionCards: [CardSpec] = []

    @AppStorage("sjel.today.snoozedDay") private var snoozedDay = ""
    @AppStorage("sjel.today.snoozedIDs") private var snoozedIDsRaw = ""
    @State private var musicBatch: MusicBatch?
    @State private var musicPhase: MusicBatch.Phase?
    @State private var backgroundTasks: [BackgroundTask] = []
    @State private var refreshID = 0
    @State private var refreshing = false
    @State private var loadedAt: Date?
    @State private var showAllTasks = false
    @State private var reviewSession: ReviewSession?
    @State private var queueFacts = DecisionQueue.Facts()
    @State private var securitySummary: SecurityDecisions?
    @State private var commuteSnapshot: CommuteSnapshot?
    @State private var nextAppointment: UpcomingEventLeaveBy?
    @State private var nextEventLeaveBy: UpcomingEventLeaveBy?
    /// The next leg that leaves at a known time.
    @State private(set) var nextLeg: TripLeg?
    @State private var tripStatus: BookedLegLiveStatus?
    @State private var checkingLeaveBy = false
    @State private var healthSummary: HealthSleepSummary?
    @State private var openTasks: [TodayTask]?
    /// nil until read, or without Reminders access.
    @State private var reminders: [TodayReminder]?
    @State private var remindersAccess = TodayReminders.access
    /// nil until read, or when Sjel has no Calendar access.
    @State private var agenda: [UpcomingEventLeaveBy]?
    @State private var allDay: [String] = []
    @State private var selectedTask: TodayTask.ID?
    @State private var dueEditing: TodayTask.ID?
    @State private var dueDraft = Date.now
    @State private var lastTaskEdit: String?
    @State private var taskEditError: String?
    @State private var undoTarget = TaskUndoTarget()
    @FocusState private var tasksFocused: Bool
    @State private var selectedCardID: String?
    @FocusState private var dashboardFocused: Bool
    @Environment(\.undoManager) private var undoManager
    @Environment(SjelNavigator.self) private var navigator
    @Environment(SjelPreferencesStore.self) private var preferences: SjelPreferencesStore?
    @State private var briefText = ""
    @State private var briefLoading = false
    @State private var briefTask: Task<Void, Never>?
    @State private var columns = 2
    /// Quantized vertical window height tier (0...3) to avoid re-measuring multiple full dashboard copies on every resize frame.
    @State private var taskLimitTier = 1
    @State private var isWindowVisible = true

    private static var todayKey: String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: .now)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    private var activeSnoozedIDs: Set<String> {
        guard snoozedDay == Self.todayKey else { return [] }
        return Set(snoozedIDsRaw.split(separator: ",").map(String.init))
    }

    private func snoozeForToday(_ id: String) {
        var current = activeSnoozedIDs
        current.insert(id)
        snoozedDay = Self.todayKey
        snoozedIDsRaw = current.sorted().joined(separator: ",")
    }

    /// Clears today's snoozes of one card. Task snoozes carry the `task:` prefix.
    private func clearSnoozedToday(tasks: Bool) {
        let kept = activeSnoozedIDs.filter { $0.hasPrefix(Self.taskSnoozePrefix) != tasks }
        snoozedDay = Self.todayKey
        snoozedIDsRaw = kept.sorted().joined(separator: ",")
    }

    private static let taskSnoozePrefix = "task:"

    /// Today's share of the queue Weekly Sweep shows in full (`DecisionQueue`).
    private var queueItems: [DecisionQueue.Item] {
        var facts = queueFacts
        facts.sjelUpdate = updater.updateAvailable ? (updater.readyToInstall ? .readyToInstall : .changesAvailable) : nil
        return DecisionQueue.items(facts).filter(\.source.isDaily)
    }

    private var queueActions: DecisionQueueActions {
        DecisionQueueActions(
            openActions: onOpenActions, openPhotos: { onSelectTool(.photoReview) }, openProjects: onOpenActions
        )
    }

    var body: some View {
        let context = momentContext
        let moments = MomentComposer.compose(context)
        let limits = Self.taskLimits(open: context.tasks?.open ?? 0, expanded: showAllTasks)
        let allowed = showAllTasks ? .max : (limits.reversed().dropFirst(min(taskLimitTier, limits.count - 1)).first ?? limits.last ?? 3)
        // Render one dashboard tree instead of measuring every task limit inside ViewThatFits during live resize.
        return ScrollView {
            page(moments, columns: columns, taskLimit: allowed)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .onGeometryChange(for: Int.self) { TodayColumns.count(width: $0.size.width) } action: { columns = $0 }
        .onGeometryChange(for: Int.self) {
            $0.size.height >= 960 ? 3 : $0.size.height >= 800 ? 2 : $0.size.height >= 640 ? 1 : 0
        } action: { taskLimitTier = $0 }
        .accessibilityIdentifier("sjel.today.overview")
        .toolbar { toolbar }
        // Keep the bar live when Today is open beside Music but another app has focus. Stop when no Sjel window is visible.
        .task(id: isWindowVisible) {
            guard isWindowVisible else { return }
            while !Task.isCancelled {
                let (batch, tasks) = await Task.detached(priority: .utility) {
                    (MusicBatch.load(), BackgroundTask.load())
                }.value
                guard !Task.isCancelled else { return }
                let phase = batch?.phase(observedRun: musicPhase == .running)
                if musicBatch != batch { musicBatch = batch }
                if musicPhase != phase { musicPhase = phase }
                if backgroundTasks != tasks { backgroundTasks = tasks }
                let active = phase == .running || !tasks.isEmpty
                try? await Task.sleep(for: .seconds(active ? 3 : 30), tolerance: .seconds(active ? 1 : 5))
            }
        }
        .task(id: refreshID) { await loadOverview() }
        .task(id: refreshID) { await HomelabStore.shared.refreshIfOld() }
        .task(id: refreshID) { await reloadReminders() }
        .task(id: Self.polledLeg(nextLeg?.id, isWindowVisible: isWindowVisible)) {
            guard isWindowVisible, nextLeg != nil else { return }
            while !Task.isCancelled {
                if let leg = nextLeg?.booked, leg.wantsLiveStatus() { tripStatus = await leg.liveStatus() }
                try? await Task.sleep(for: .seconds(120))
            }
        }
        .task(id: refreshID) { await FinanceOverviewStore.shared.refreshIfOld() }
        .task(id: refreshID) { await loadPersonalDetails() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refreshID += 1 }
        // The system reports a change only while a store lives. An account that syncs reports many in a row.
        .task { _ = DeviceCalendar.shared }
        .onReceive(NotificationCenter.default.publisher(for: DeviceCalendar.changed).debounce(for: .seconds(2), scheduler: RunLoop.main)) { _ in
            if loadedAt != nil { refreshID += 1 }
        }
        // Granting Calendar access happens in System Settings. Read again when Sjel comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if loadedAt != nil, agenda == nil { refreshID += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { _ in
            // The menu bar item is always visible, and it cannot become the main window.
            isWindowVisible = NSApp.windows.contains { $0.canBecomeMain && $0.occlusionState.contains(.visible) }
        }
        .onDisappear {
            briefTask?.cancel()
            briefTask = nil
            briefLoading = false
        }
    }

    /// The leg that Today asks about every two minutes. Nil while nobody can see the answer.
    nonisolated static func polledLeg<ID>(_ id: ID?, isWindowVisible: Bool) -> ID? { isWindowVisible ? id : nil }

    /// The whole page. The loaders stay on `body`, so a snapshot test draws this without live data.
    func page(_ moments: [Moment], columns: Int, taskLimit: Int = 3) -> some View {
        let primary = primaryAction(moments)
        let lead = moments.first { $0.prominence == .lead && !Self.healthKinds.contains($0.kind) && $0.kind != .tasks }
        let cards = cards(moments.filter { $0.id != lead?.id }, primary: primary, taskLimit: taskLimit,
                          showsEvent: moments.contains { $0.kind == .event && $0.prominence != .quiet })
        let density = preferences?.value.density ?? .comfortable
        return VStack(alignment: .leading, spacing: density.cardSpacing) {
            if let lead { momentCard(lead, isPrimary: primary == .moment(lead.kind), taskLimit: taskLimit, isLead: true).todayHighlight(true) }
            TodaySearchField()
            ForEach(extensionCards) { card in
                SjelCardSpecView(card: card) { action in
                    handleCardAction(action, for: card)
                }
            }
            HStack(alignment: .top, spacing: density.cardSpacing) {
                ForEach(Array(TodayColumns.fill(cards, columns: columns).enumerated()), id: \.offset) { _, column in
                    VStack(spacing: density.cardSpacing) {
                        ForEach(column) { card in
                            let isSelected = selectedCardID == card.id
                            card.content.todayHighlight(card.isHighlighted)
                                .environment(\.todayPanelFills, card.id == column.last?.id)
                                .overlay {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous)
                                            .strokeBorder(Color.accentColor, lineWidth: 2)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .contentShape(RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
                                .onTapGesture { selectedCardID = card.id }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            // The last panel of each column grows, so the columns end on one line.
            .fixedSize(horizontal: false, vertical: true)
            ForEach(moments.filter { $0.prominence == .quiet && ![.playing, .event].contains($0.kind) }) { quietLine($0) }
            if briefLoading || !briefText.isEmpty { onDeviceBriefCard }
        }
        .font(.body)
        .padding(density.cardPadding)
        .frame(maxWidth: 1400)
        .frame(maxWidth: .infinity)
        .focusable()
        .focused($dashboardFocused)
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { moveCardSelection(step: 1, in: cards) }
        .onKeyPress(.upArrow) { moveCardSelection(step: -1, in: cards) }
        .onKeyPress(.escape) {
            selectedCardID = nil
            return .handled
        }
        .onKeyPress(.return) { openSelectedCard() }
        .onKeyPress(.space) { openSelectedCard() }
        .task(id: refreshID) { reloadExtensionCards() }
    }

    private func reloadExtensionCards() {
        guard let cardStore else { return }
        let allowed = actions.map { Set($0.actions.map(\.id)) }
        extensionCards = cardStore.loadCards(allowedActionIDs: allowed).filter { !$0.isResolved }
    }

    private func handleCardAction(_ action: CardSpec.ActionRef, for card: CardSpec) {
        guard let actions else { return }
        Task {
            _ = await actions.execute(
                id: action.actionID,
                targetID: card.id,
                payload: ["actionID": action.actionID, "value": action.value ?? ""],
                source: "mac.today",
                confirmed: true
            )
            reloadExtensionCards()
        }
    }

    private func moveCardSelection(step: Int, in cards: [TodayCard]) -> KeyPress.Result {
        guard !cards.isEmpty else { return .ignored }
        let ids = cards.map(\.id)
        if let current = selectedCardID, let idx = ids.firstIndex(of: current) {
            let next = (idx + step + ids.count) % ids.count
            selectedCardID = ids[next]
        } else {
            selectedCardID = step >= 0 ? ids.first : ids.last
        }
        return .handled
    }

    private func openSelectedCard() -> KeyPress.Result {
        guard let selectedCardID else { return .ignored }
        switch selectedCardID {
        case "decisions": onOpenActions()
        case "health": onOpenSleep()
        case "music": onOpenMusicQueue()
        case "finance": openFinance()
        case "departure", "trip": onSelectTool(.trip)
        case "playing", "focus", "windDown": onSelectTool(.soundscape)
        default: break
        }
        return .handled
    }

    /// Every card below the lead, most relevant first. To add a card, add one entry here.
    private func cards(_ moments: [Moment], primary: TodayPrimaryAction?, taskLimit: Int, showsEvent: Bool) -> [TodayCard] {
        var cards: [TodayCard] = moments.compactMap { moment in
            guard !Self.healthKinds.contains(moment.kind), moment.prominence != .quiet || moment.kind == .playing else { return nil }
            let isPrimary = primary == .moment(moment.kind)
            return TodayCard("\(moment.kind)", rows: rows(of: moment.kind, taskLimit: taskLimit), isHighlighted: isPrimary) {
                momentCard(moment, isPrimary: isPrimary, taskLimit: taskLimit)
            }
        }
        let health = moments.first { Self.healthKinds.contains($0.kind) }
        if let rest = RestSummary.make(history: sleep.history, health: healthSummary) {
            let isPrimary = health.map { primary == .moment($0.kind) } ?? false
            cards.append(TodayCard("health", rows: health == nil ? 2 : 3, isHighlighted: isPrimary) {
                healthCard(rest, advice: health, isPrimary: isPrimary)
            })
        } else if let health {
            let isPrimary = primary == .moment(health.kind)
            cards.append(TodayCard("health", rows: 2, isHighlighted: isPrimary) { advice(health, isPrimary: isPrimary) })
        }
        let later = laterEvents(hidingHero: showsEvent)
        if !later.isEmpty || !allDay.isEmpty {
            cards.append(TodayCard("later", rows: 1 + later.count + (allDay.isEmpty ? 0 : 1)) { agendaCard(later) })
        }
        if let musicBatch, let musicPhase {
            cards.append(TodayCard("music", rows: 2) {
                MusicBatchBanner(batch: musicBatch, phase: musicPhase, openQueue: onOpenMusicQueue)
            })
        }
        let background = backgroundTasks.filter { $0.phase() != nil }
        if !background.isEmpty {
            cards.append(TodayCard("background", rows: 1 + background.count) { BackgroundTasksCard(tasks: background) })
        }
        cards.append(TodayCard("finance", rows: 3, isHighlighted: primary == .financeImport) {
            FinanceCard(store: finance, open: openFinance, isPrimary: primary == .financeImport)
        })
        return cards
    }

    private func rows(of kind: Moment.Kind, taskLimit: Int) -> Int {
        switch kind {
        case .tasks: 2 + min(visibleTasks.count, taskLimit) + (reminders?.count ?? 0)
        case .decisions: 4
        case .windDown, .focus, .playing: 3
        default: 2
        }
    }

    /// Skip candidates that would show exactly the same rows as the next smaller page.
    static func taskLimits(open: Int, expanded: Bool) -> [Int] {
        if expanded { return [.max] }
        return [12, 9, 6, 3].filter { $0 == 3 || open > $0 - 3 }
    }

    /// Sleep, rest and recovery share the Health card.
    private static let healthKinds: Set<Moment.Kind> = [.recovery, .earlyStart, .week]

    private func healthCard(_ rest: RestSummary, advice: Moment?, isPrimary: Bool) -> some View {
        TodayPanel("Health", systemImage: "heart", open: onOpenSleep) {
            if isPrimary {
                Button(advice?.action?.title ?? "Sleep plan", action: onOpenSleep).buttonStyle(ActionButtonStyle(isPrimary: true))
            }
        } content: {
            HStack(alignment: .top, spacing: SjelSpacing.xl) {
                if let hours = rest.lastNightHours { metric("Last night", Self.hours(hours)) }
                if let hours = rest.weekAverageHours { metric("7-day average", Self.hours(hours)) }
                if let score = healthSummary?.recoveryScore { metric("Recovery", "\(Int(score))") }
            }
            if let text = advice?.detail ?? advice?.title {
                Text(text).foregroundStyle(SjelText.secondary).lineLimit(1).help(text)
            }
        }
        .accessibilityIdentifier("sjel.today.health")
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.semibold).monospacedDigit())
            Text(label).font(.callout).foregroundStyle(SjelText.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private static func hours(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0...1)))) h"
    }

    /// Nil while the due date popover is open, because its **Save** is the prominent button then.
    private func primaryAction(_ moments: [Moment]) -> TodayPrimaryAction? {
        guard dueEditing == nil else { return nil }
        return .choose(moments: moments, eventHasPlace: heroEvent?.location.isEmpty == false,
                       canImport: finance.overview?.importCommand != nil)
    }

    // MARK: - Moments

    /// What Today knows now, for `MomentComposer`. Nil fields mean "not read yet".
    var momentContext: MomentContext {
        let daily = DecisionQueue.daily(queueItems, snoozed: activeSnoozedIDs)
        let total = daily.reduce(0) { $0 + $1.count }
        let headline: String = switch daily.count {
        case 0: ""
        case 1 where daily[0].source == .security: securitySummary?.headline ?? daily[0].title
        case 1: daily[0].title
        default: "\(daily[0].title) and \(sjelCount(daily.count - 1, "more item"))"
        }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let tasks = openTasks.map { _ in
            let shown = visibleTasks
            return MomentContext.Tasks(
                open: shown.count,
                overdue: shown.count { ($0.due ?? .distantFuture) < today },
                dueToday: shown.count { $0.due.map(calendar.isDateInToday) ?? false },
                top: shown.first?.title
            )
        }
        return MomentContext(
            now: .now,
            place: .atMac,
            decisions: loadedAt == nil ? nil : MomentContext.Decisions(
                count: total, headline: headline, urgent: daily.contains(where: \.urgent),
                firstID: securitySummary?.steps.first?.id
            ),
            decisionsProblem: loadedAt == nil ? "Checking…" : nil,
            nextEvent: heroEvent.map { MomentContext.Timed(title: $0.title, start: $0.startDate, detail: $0.location) },
            nextDeparture: nextLeg.flatMap { leg in
                leg.time.starts.map { MomentContext.Timed(title: leg.route ?? leg.title, start: $0, detail: leg.code) }
            },
            tasks: tasks,
            playing: soundscape.isPlaying ? soundscape.soundTitle : nil,
            missingAccess: loadedAt != nil && agenda == nil ? ["Calendar"] : [],
            rest: RestSummary.make(history: sleep.history, health: healthSummary).map {
                MomentContext.Rest(lastNightHours: $0.lastNightHours, weekAverageHours: $0.weekAverageHours,
                                   previousWeekAverageHours: $0.previousWeekAverageHours, freshWakes: $0.freshWakes,
                                   groggyWakes: $0.groggyWakes, readyMinutes: sleep.readyMinutes)
            },
            homelab: HomelabStore.shared.attention.map {
                MomentContext.Homelab(nodesNeedingYou: $0.nodesNeedingYou, headline: $0.headline, critical: $0.critical)
            },
            preferences: preferences?.value ?? SjelPreferences()
        )
    }

    /// The rich card for a moment. The composer chose it and its place; this only draws it.
    @ViewBuilder
    private func momentCard(_ moment: Moment, isPrimary: Bool, taskLimit: Int, isLead: Bool = false) -> some View {
        switch moment.kind {
        case .departure, .trip: tripCard(isPrimary: isPrimary, isLead: isLead)
        case .event: eventCard(isPrimary: isPrimary, isLead: isLead)
        case .decisions, .decisionsUnknown: decisions(action: moment.action, isPrimary: isPrimary)
        case .tasks: tasksCard(limit: taskLimit)
        case .windDown, .focus, .playing: TodayPanel { listening(moment, isPrimary: isPrimary) }
        case .recovery, .earlyStart, .week: advice(moment, isPrimary: isPrimary)
        case .access: quietLine(moment)
        case .homelab: homelabCard(moment, isPrimary: isPrimary)
        }
    }

    private func homelabCard(_ moment: Moment, isPrimary: Bool) -> some View {
        TodayPanel("Homelab", systemImage: "server.rack", open: { onSelectTool(.homelab) }) {
            if isPrimary {
                Button("Open Homelab") { onSelectTool(.homelab) }
                    .buttonStyle(ActionButtonStyle(isPrimary: true))
                    .accessibilityIdentifier("sjel.today.homelab")
            }
        } content: {
            TodayRow(moment.title, detail: moment.detail, systemImage: "exclamationmark.circle.fill",
                     tint: moment.prominence == .lead ? .red : .orange)
        }
    }

    @ViewBuilder
    private func quietLine(_ moment: Moment) -> some View {
        if moment.kind == .playing {
            TodayPanel { listening(moment, isPrimary: false) }
        } else {
            HStack(spacing: 10) {
                Image(systemName: moment.kind == .access ? "lock" : "calendar")
                    .foregroundStyle(SjelText.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(moment.title).fontWeight(.medium)
                if let detail = moment.detail { Text(detail).foregroundStyle(SjelText.secondary) }
                Spacer()
                if moment.kind == .access {
                    Button("Allow Access…") { ConnectionSettings.shared.open(.general, using: openSettings) }.buttonStyle(.sjelLink)
                } else if moment.route == .calendar {
                    Button("Calendar") { onSelectTool(.calendarReview) }.buttonStyle(.sjelLink)
                }
            }
            .padding(.horizontal, SjelSpacing.xs)
        }
    }

    /// The event Today leads with: one without a place, else the next one you travel to.
    private var heroEvent: UpcomingEventLeaveBy? {
        nextAppointment?.location.isEmpty == true ? nextAppointment : nextEventLeaveBy
    }

    @ViewBuilder private func tripCard(isPrimary: Bool, isLead: Bool) -> some View {
        if let leg = nextLeg, let departs = leg.time.starts {
            heroRow(
                leadVerb: isLead ? "Departs" : nil,
                time: departs,
                title: leg.route ?? leg.title,
                systemImage: leg.systemImage,
                caption: leg.code,
                estimate: tripDetail(leg)
            ) {
                Button("Open trip") { onSelectTool(.trip) }.buttonStyle(ActionButtonStyle(isPrimary: isPrimary))
            }
            .accessibilityIdentifier("sjel.today.next")
        }
    }

    /// Live delay and platform when known, then the seat. The trip name when there is nothing better. Last, the age of an old plan.
    private func tripDetail(_ leg: TripLeg) -> String {
        var parts: [String] = []
        if let tripStatus, tripStatus.code == leg.booked?.code, tripStatus.isLive {
            parts.append(tripStatus.headline)
            if let platform = tripStatus.platform { parts.append("\(leg.mode == .flight ? "Gate" : "Platform") \(platform)") }
        }
        if let seat = leg.booked?.coachSeat { parts.append(seat) }
        if parts.isEmpty { parts.append(leg.tripTitle) }
        if leg.isFromHomelab, let age = trips.age() { parts.append(age) }
        return parts.joined(separator: " · ")
    }

    /// The next event with when to leave.
    @ViewBuilder private func eventCard(isPrimary: Bool, isLead: Bool) -> some View {
            if let event = heroEvent {
                heroRow(leadVerb: isLead ? "Starts" : nil, time: event.startDate, title: event.title, systemImage: "calendar",
                        caption: event.location, estimate: event.p95Headline) {
                    if event.location.isEmpty {
                        Button("Open calendar") { onSelectTool(.calendarReview) }.buttonStyle(.glass)
                    } else {
                        Button(checkingLeaveBy ? "Checking…" : "When to leave") { checkDeparture(event) }
                            .buttonStyle(ActionButtonStyle(isPrimary: isPrimary))
                            .disabled(checkingLeaveBy)
                    }
                }
            }
    }

    /// One line in a panel. With `leadVerb`, it is the large title of the page and stands on the window itself.
    private func heroRow<Action: View>(
        leadVerb: String?, time: Date, title: String, systemImage: String, caption: String, estimate: String?,
        @ViewBuilder action: () -> Action
    ) -> some View {
        let action = action()
        let caption = [caption, estimate ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        return Group {
            if let leadVerb {
                HStack(alignment: .bottom, spacing: SjelSpacing.m) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(title, systemImage: systemImage).font(.title3.weight(.medium)).lineLimit(1)
                        TimelineView(.everyMinute) { context in
                            Text(Self.leadTitle(leadVerb, at: time, now: context.date))
                                .font(.largeTitle.weight(.bold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .accessibilityAddTraits(.isHeader)
                        if !caption.isEmpty { Text(caption).foregroundStyle(SjelText.secondary).lineLimit(1).help(caption) }
                    }
                    Spacer(minLength: SjelSpacing.s)
                    action
                }
                .padding(.horizontal, SjelSpacing.xs)
            } else {
                TodayPanel {
                    HStack(spacing: SjelSpacing.m) {
                        Image(systemName: systemImage).foregroundStyle(SjelText.secondary).frame(width: 20).accessibilityHidden(true)
                        Text(Self.shortTime(time)).font(.title3.weight(.semibold).monospacedDigit()).fixedSize()
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).fontWeight(.semibold).lineLimit(1)
                            if !caption.isEmpty { Text(caption).foregroundStyle(SjelText.secondary).lineLimit(1).help(caption) }
                        }
                        Spacer(minLength: SjelSpacing.s)
                        action
                    }
                }
            }
        }
    }

    /// "Departs in 40 min, 09:40" within two hours, else "Departs Tomorrow 09:40". A late train has not departed, so it is "Due 09:40".
    static func leadTitle(_ verb: String, at time: Date, now: Date) -> String {
        let minutes = Int((time.timeIntervalSince(now) / 60).rounded(.up))
        switch minutes {
        case 1...120: return "\(verb) in \(minutes) min, \(shortTime(time))"
        case ...0: return "\(verb == "Departs" ? "Due" : "Started") \(shortTime(time))"
        default: return "\(verb) \(shortTime(time))"
        }
    }

    /// "09:40" today, "Tomorrow 09:40", else "Wed 24 Dec, 09:40".
    private static func shortTime(_ date: Date) -> String {
        let time = date.formatted(.dateTime.hour().minute())
        if Calendar.current.isDateInToday(date) { return time }
        if Calendar.current.isDateInTomorrow(date) { return "Tomorrow \(time)" }
        return "\(date.formatted(.dateTime.weekday().month().day())), \(time)"
    }

    private func checkDeparture(_ event: UpcomingEventLeaveBy) {
        checkingLeaveBy = true
        Task {
            let headline = await CommuteSnapshot.computeLeaveByP95(for: event)
            if nextEventLeaveBy?.startDate == event.startDate && nextEventLeaveBy?.location == event.location {
                nextEventLeaveBy?.p95Headline = headline
            }
            checkingLeaveBy = false
        }
    }

    private func decisions(action: Moment.Action?, isPrimary: Bool) -> some View {
        let snoozed = activeSnoozedIDs
        let all = queueItems
        let visible = DecisionQueue.daily(all, snoozed: snoozed)
        let hidden = all.count - visible.count
        // Each row counts its own items, so the security rows add up to the sidebar badge (`SecurityDecisions.badge`).
        let total = visible.reduce(0) { $0 + $1.count }
        return TodayPanel("Needs you", systemImage: "bell", count: total, open: onOpenActions) {
            if hidden > 0 {
                Button("\(hidden) snoozed") { clearSnoozedToday(tasks: false) }.buttonStyle(.sjelLink).help("Show them again")
            }
            if let action, case .decision(let id) = action.route {
                Button(action.title) { navigator.walkThrough(from: id) }
                    .buttonStyle(ActionButtonStyle(isPrimary: isPrimary))
                    .help("Go through each decision with why and what to do")
            }
        } content: {
            if visible.isEmpty {
                Text(loadedAt == nil ? "Checking…" : "Nothing waits.").foregroundStyle(SjelText.secondary)
            }
            ForEach(visible) { item in
                Button { queueActions.perform(item.source) } label: {
                    TodayRow(item.title, detail: item.detail.replacing(/\s\([a-z]+(-[a-z]+)+\)$/, with: ""),
                             systemImage: item.source.systemImage, tint: item.tint)
                }
                .buttonStyle(.plain)
                .accessibilityHint(item.source.actionLabel)
                .contextMenu {
                    Button(item.source.actionLabel) { queueActions.perform(item.source) }
                    if item.canSnooze { Button("Snooze Until Tomorrow") { snoozeForToday(item.id) } }
                }
            }
        }
        .accessibilityIdentifier("sjel.today.decisions")
    }

    /// A sleep suggestion from the adaptive moments. It opens the sleep plan; it never arms anything.
    private func advice(_ moment: Moment, isPrimary: Bool) -> some View {
        TodayPanel("Health", systemImage: "heart", open: onOpenSleep) {
            if isPrimary {
                Button(moment.action?.title ?? "Sleep plan", action: onOpenSleep).buttonStyle(ActionButtonStyle(isPrimary: true))
            }
        } content: {
            TodayRow(moment.title, detail: moment.detail)
        }
    }

    /// The player. In the evening it offers sleep first, in the morning a focus block.
    private func listening(_ moment: Moment, isPrimary: Bool) -> some View {
        let kind = moment.kind
        return HStack(spacing: SjelSpacing.m) {
            Button { soundscape.togglePlayPause() } label: {
                Image(systemName: soundscape.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 30, height: 30)
                    .background(.fill.tertiary, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(soundscape.isPlaying ? "Pause Soundscape" : "Play Soundscape")
            Button { onSelectTool(.soundscape) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(soundscape.soundTitle).fontWeight(.semibold)
                    Group {
                        if soundscape.isPlaying, let end = soundscape.sessionEndDate {
                            Text(end, style: .timer).monospacedDigit()
                        } else if kind != .playing, let detail = moment.detail {
                            // The composer's reason: the calendar gap, a short night, an early start.
                            Text(detail).help(detail)
                        } else {
                            Text(soundscape.isPlaying ? "Playing" : "Paused")
                        }
                    }
                    .foregroundStyle(SjelText.secondary).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: SjelSpacing.s)
            if kind == .windDown {
                Button("Wind Down", action: startSleepScene)
                    .buttonStyle(ActionButtonStyle(isPrimary: isPrimary))
                    .help("Play the sleep sound, enable noise cancellation and open the sleep timer")
            } else {
                focusButton(minutes: kind == .focus ? moment.minutes ?? MomentComposer.shortFocusMinutes : MomentComposer.shortFocusMinutes)
                    .buttonStyle(ActionButtonStyle(isPrimary: isPrimary))
            }
            Menu("Scenes", systemImage: "ellipsis") {
                Text("Suggested: \(suggestedScene.rawValue.capitalized)")
                Button("Commute · ambient voice") { sony.setMode(.ambient, level: 12, voice: true) }
                Button("Sleep · noise cancellation", action: startSleepScene)
                Button("Headphones") { onSelectTool(.sonyHeadphones) }
                Divider()
                Button("Pop Out Soundscape", systemImage: "macwindow.on.rectangle", action: onPopOutSoundscape)
            }
            .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }

    private func focusButton(minutes: Int) -> some View {
        Button("Focus \(minutes) min") {
            soundscape.mode = .focus
            soundscape.startTimedSession(minutes: minutes)
            if !soundscape.isPlaying { soundscape.togglePlayPause() }
            sony.ancMode = .noiseCancelling
        }
        .help("Start Focus and enable noise cancellation on connected Sony headphones")
    }

    private func startSleepScene() {
        soundscape.mode = .sleep
        if !soundscape.isPlaying { soundscape.togglePlayPause() }
        sony.ancMode = .noiseCancelling
        onSelectTool(.soundscape)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if updater.updateAvailable, !updater.isUpdating {
                Button("Rebuild & Relaunch", systemImage: "arrow.down.circle") { updater.rebuildAndRelaunch() }
                    .help(updater.statusMessage ?? "Sjel update available")
            }
            Menu("More", systemImage: "ellipsis") {
                Button("Weekly sweep", systemImage: "checklist", action: onOpenWeeklySweep)
                if musicPhase == nil {
                    Button("Music imports", systemImage: "music.note.list", action: onOpenMusicQueue)
                }
                if let session = reviewSession, session.page.ids.count > session.marks.count {
                    Button("Resume photos", systemImage: "photo.stack") { onSelectTool(.photoReview) }
                }
                Button("Summarize locally", systemImage: "sparkles", action: refreshBrief).disabled(briefLoading)
                if remindersAccess == .notAsked {
                    Button("Show Reminders due today", systemImage: "list.bullet") {
                        Task {
                            _ = await TodayReminders.requestAccess()
                            remindersAccess = TodayReminders.access
                            await reloadReminders()
                        }
                    }
                }
            }
            Button("Refresh", systemImage: "arrow.clockwise") { refreshID += 1 }
                .keyboardShortcut("r", modifiers: .command)
                .help(loadedAt.map { "Refresh Today (⌘R). Last read \($0.formatted(date: .omitted, time: .shortened))" } ?? "Refresh Today (⌘R)")
                .disabled(refreshing)
        }
    }

    private enum SuggestedScene: String { case focus, commute, sleep, sweep }

    private var suggestedScene: SuggestedScene {
        let now = Date.now
        let hour = Calendar.current.component(.hour, from: now)
        let weekday = Calendar.current.component(.weekday, from: now)
        if let leave = nextEventLeaveBy, leave.startDate.timeIntervalSince(now) > -900, leave.startDate.timeIntervalSince(now) < 5400 {
            return .commute
        }
        if let departs = nextLeg?.time.starts, departs.timeIntervalSince(now) > -900, departs.timeIntervalSince(now) < 5400 {
            return .commute
        }
        if hour >= 22 || hour < 5 {
            return .sleep
        }
        if weekday == 1 && !DecisionQueue.daily(queueItems, snoozed: activeSnoozedIDs).isEmpty {
            return .sweep
        }
        return .focus
    }

    private var onDeviceBriefCard: some View {
        SjelCard(spacing: SjelSpacing.s, padding: SjelSpacing.m) {
            HStack(spacing: SjelSpacing.s) {
                Label("On-Device Brief", systemImage: "sparkles")
                    .font(.headline)
                if briefLoading {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button {
                    refreshBrief()
                } label: {
                    Label(briefLoading ? "Updating…" : "Refresh", systemImage: "arrow.clockwise")
                        .foregroundStyle(SjelText.secondary)
                }
                .buttonStyle(.borderless)
                .disabled(briefLoading)
                .help("Refresh Needs You and upcoming bookings from trip notes")
            }

            if briefText.isEmpty {
                Text(briefLoading ? "Reading Needs You and trip notes…" : "Click Refresh to generate a local brief.")
                    .foregroundStyle(SjelText.secondary)
            } else {
                Text(briefText)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func refreshBrief() {
        briefTask?.cancel()
        briefLoading = true
        let vaultRoot = SjelPaths.vault
        briefTask = Task {
            let reply = await MacOnDeviceIntelligence.dailyBrief(vaultRoot: vaultRoot, trips: trips)
            guard !Task.isCancelled else { return }
            briefText = reply.text
            briefLoading = false
        }
    }

    private var visibleTasks: [TodayTask] {
        let snoozed = activeSnoozedIDs
        return (openTasks ?? []).filter { !snoozed.contains($0.snoozeID) }
    }

    private func tasksCard(limit: Int) -> some View {
        let tasks = visibleTasks
        let shown = Array(tasks.prefix(limit))
        let snoozedCount = (openTasks?.count ?? 0) - tasks.count
        return TodayPanel("Priorities", systemImage: "checklist", count: tasks.count) {
            if snoozedCount > 0 {
                Button("\(snoozedCount) snoozed") { clearSnoozedToday(tasks: true) }.buttonStyle(.sjelLink).help("Show them again")
            }
            if tasks.count > limit || showAllTasks {
                Button(showAllTasks ? "Show fewer" : "Show all") { showAllTasks.toggle() }.buttonStyle(.sjelLink)
            }
        } content: {
            if let openTasks {
                if openTasks.isEmpty {
                    Text("No open project tasks.").foregroundStyle(SjelText.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(shown) { task in taskRow(task) }
                }
                .focusable()
                .focused($tasksFocused)
                .focusEffectDisabled()
                .onKeyPress(characters: .init(charactersIn: "jkxdsJK\r")) { press in
                    handleTaskKey(press.characters, in: shown)
                }
                .onKeyPress(.downArrow) { handleTaskKey("j", in: shown) }
                .onKeyPress(.upArrow) { handleTaskKey("k", in: shown) }
                .onKeyPress(.return) { handleTaskKey("\r", in: shown) }
                .accessibilityHint("Arrow keys or J and K select a task. X marks it done, D toggles in progress, S snoozes it until tomorrow, Return opens it.")
                if let message = taskEditError ?? lastTaskEdit {
                    HStack(spacing: 8) {
                        Image(systemName: taskEditError == nil ? "checkmark.circle" : "exclamationmark.triangle")
                            .foregroundStyle(taskEditError == nil ? Color.green : .orange)
                        Text(message).foregroundStyle(SjelText.secondary).lineLimit(2)
                        Spacer(minLength: 0)
                        if taskEditError == nil, undoManager?.canUndo == true {
                            Button("Undo ⌘Z") { undoManager?.undo() }.controlSize(.small)
                        }
                    }
                    .font(.callout)
                    .transition(.opacity)
                }
                if tasksFocused {
                    Text("J K · X done · D doing · S snooze").font(.callout).foregroundStyle(SjelText.secondary)
                }
            } else {
                Text(loadedAt == nil ? "Reading project tasks…" : "Can’t read the Projects folder. Check the vault and refresh.")
                    .foregroundStyle(SjelText.secondary)
            }
            remindersSection
        }
        .accessibilityIdentifier("sjel.today.tasks")
    }

    private func taskRow(_ task: TodayTask) -> some View {
        let selected = tasksFocused && selectedTask == task.id
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button { completeTask(task) } label: {
                Image(systemName: task.doing ? "circle.lefthalf.filled" : "circle")
                    .font(.body)
                    .foregroundStyle(task.priority == 1 ? Color.accentColor : .secondary)
            }
            .buttonStyle(.borderless)
            .help("Mark done (X)")
            .accessibilityLabel("Mark \(task.title) done")
            Text(task.title).lineLimit(1).help("\(task.title) · \(task.project)")
            Spacer(minLength: SjelSpacing.s)
            if let deadline = task.deadline(now: .now) {
                Text(deadline).font(.callout).fixedSize()
                    .foregroundStyle(deadline.hasPrefix("Overdue") ? AnyShapeStyle(.red) : AnyShapeStyle(SjelText.secondary))
            }
        }
        .padding(.vertical, 4)
        .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { openTask(task) }
        .onTapGesture {
            selectedTask = task.id
            tasksFocused = true
        }
        .contextMenu {
            Button("Mark Done") { completeTask(task) }
            Button(task.doing ? "Move Back to Open" : "Start (In Progress)") { toggleDoing(task) }
            Button("Snooze Until Tomorrow") { snoozeTask(task) }
            Divider()
            Button("Set Due Date…") {
                dueDraft = task.due ?? Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now
                dueEditing = task.id
            }
            if task.due != nil { Button("Clear Due Date") { setDue(task, to: nil) } }
            Divider()
            Button("Cancel Task", role: .destructive) { editTask(task, ["status": "cancelled"], done: "Cancelled") }
            Button(task.record == nil ? "Open in Obsidian" : "Open in Browser") { openTask(task) }
        }
        .popover(isPresented: Binding(get: { dueEditing == task.id }, set: { if !$0 { dueEditing = nil } })) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Due date").font(.headline)
                Text("Only for a confirmed deadline or agreed target.").font(.callout).foregroundStyle(SjelText.secondary)
                DatePicker("Due", selection: $dueDraft, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                HStack {
                    Button("Cancel") { dueEditing = nil }
                    Spacer()
                    Button("Save") {
                        dueEditing = nil
                        setDue(task, to: dueDraft)
                    }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(SjelSpacing.l)
            .frame(width: 260)
        }
    }

    private func handleTaskKey(_ key: String, in shown: [TodayTask]) -> KeyPress.Result {
        guard !shown.isEmpty else { return .ignored }
        let index = shown.firstIndex { $0.id == selectedTask }
        switch key.lowercased() {
        case "j": selectedTask = shown[min((index ?? -1) + 1, shown.count - 1)].id
        case "k": selectedTask = shown[max((index ?? shown.count) - 1, 0)].id
        default:
            guard let index else { return .ignored }
            let task = shown[index]
            // Keep the selection on the same position after the row leaves the list.
            let next = shown.indices.contains(index + 1) ? shown[index + 1].id : index > 0 ? shown[index - 1].id : nil
            switch key {
            case "x", "X": completeTask(task); selectedTask = next
            case "d", "D": toggleDoing(task)
            case "s", "S": snoozeTask(task); selectedTask = next
            case "\r": openTask(task)
            default: return .ignored
            }
        }
        return .handled
    }

    private func openTask(_ task: TodayTask) {
        if task.record == nil { SjelPaths.openInObsidian(task.relativePath) } else { NSWorkspace.shared.open(task.url) }
    }

    private func completeTask(_ task: TodayTask) {
        editTask(task, ["status": "done"], done: "Done")
    }

    private func toggleDoing(_ task: TodayTask) {
        editTask(task, ["status": task.doing ? "open" : "doing"], done: task.doing ? "Back to open" : "In progress")
    }

    private func setDue(_ task: TodayTask, to date: Date?) {
        let value = date.map { TodayTask.dayFormatter().string(from: $0) } ?? ""
        editTask(task, ["due": value], done: date == nil ? "Due date cleared" : "Due \(value)")
    }

    /// Snooze is local to this Mac and ends tomorrow. The Task rules keep `due:` for real deadlines.
    private func snoozeTask(_ task: TodayTask) {
        snoozeForToday(task.snoozeID)
        lastTaskEdit = "Snoozed until tomorrow: \(task.title)"
        taskEditError = nil
        undoManager?.registerUndo(withTarget: undoTarget) { _ in
            MainActor.assumeIsolated {
                let id = task.snoozeID
                snoozedIDsRaw = activeSnoozedIDs.subtracting([id]).sorted().joined(separator: ",")
                lastTaskEdit = nil
            }
        }
        undoManager?.setActionName("Snooze Task")
    }

    /// Saves the change, then updates the list without a full reload. ⌘Z takes it back.
    private func editTask(_ task: TodayTask, _ changes: TaskNoteEdit.Fields, done label: String) {
        Task {
            do {
                let undo = try await task.save(changes, store: SjelPaths.records)
                withAnimation(.snappy) { applyLocally(changes, to: task) }
                lastTaskEdit = "\(label): \(task.title)"
                taskEditError = nil
                undoManager?.registerUndo(withTarget: undoTarget) { _ in
                    MainActor.assumeIsolated { undoTaskEdit(undo) }
                }
                undoManager?.setActionName(label)
                // The next change of a record starts from its new version.
                if task.record != nil { await reloadTasks() }
            } catch {
                taskEditError = error.localizedDescription
            }
        }
    }

    private func undoTaskEdit(_ undo: @escaping TodayTask.Undo) {
        lastTaskEdit = nil
        Task {
            do { try await undo() } catch { taskEditError = error.localizedDescription }
            await reloadTasks()
        }
    }

    private func applyLocally(_ changes: TaskNoteEdit.Fields, to task: TodayTask) {
        guard var tasks = openTasks, let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        if let status = changes["status"] {
            if status == "done" || status == "cancelled" {
                tasks.remove(at: index)
            } else {
                tasks[index].doing = status == "doing"
            }
        }
        if let due = changes["due"], tasks.indices.contains(index), tasks[index].id == task.id {
            tasks[index].due = TodayTask.dayFormatter().date(from: due)
        }
        openTasks = tasks.sorted(by: TodayTask.rank(day: Calendar.current.startOfDay(for: .now)))
    }

    /// Reminders due by tonight, below the project tasks. Completing one writes it in Reminders; ⌘Z reopens it.
    @ViewBuilder
    private var remindersSection: some View {
        switch remindersAccess {
        case .granted:
            if let reminders, !reminders.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(reminders) { reminder in reminderRow(reminder) }
                }
                .accessibilityIdentifier("sjel.today.reminders")
            }
        case .notAsked, .denied:
            EmptyView()
        }
    }

    private func reminderRow(_ reminder: TodayReminder) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button { completeReminder(reminder) } label: {
                Image(systemName: "circle").font(.body).foregroundStyle(SjelText.secondary)
            }
            .buttonStyle(.borderless)
            .help("Mark done in Reminders")
            .accessibilityLabel("Mark \(reminder.title) done")
            Text(reminder.title).lineLimit(1).help("\(reminder.title) · \(reminder.list)")
            Spacer(minLength: SjelSpacing.s)
            if let due = reminder.due {
                let overdue = due < Calendar.current.startOfDay(for: .now)
                Text(overdue ? "Overdue · \(due.formatted(.dateTime.month(.abbreviated).day()))" : "Today").font(.callout).fixedSize()
                    .foregroundStyle(overdue ? AnyShapeStyle(.red) : AnyShapeStyle(SjelText.secondary))
            }
        }
        .padding(.vertical, 4)
    }

    private func completeReminder(_ reminder: TodayReminder) {
        do {
            try TodayReminders.setCompleted(reminder.id, true)
            withAnimation(.snappy) { reminders?.removeAll { $0.id == reminder.id } }
            lastTaskEdit = "Done: \(reminder.title)"
            taskEditError = nil
            undoManager?.registerUndo(withTarget: undoTarget) { _ in
                MainActor.assumeIsolated {
                    lastTaskEdit = nil
                    do { try TodayReminders.setCompleted(reminder.id, false) } catch { taskEditError = error.localizedDescription }
                    Task { await reloadReminders() }
                }
            }
            undoManager?.setActionName("Complete Reminder")
        } catch {
            taskEditError = error.localizedDescription
        }
    }

    private func reloadReminders() async {
        remindersAccess = TodayReminders.access
        if !MacPlan.books.tasks.isLoaded { await MacPlan.books.tasks.open() }
        let loaded = await TodayReminders.load()?.filter { MacPlan.books.tasks.record($0.copy) == nil }
        withAnimation(.snappy) { reminders = loaded }
    }

    private func reloadTasks() async {
        let tasks = await TodayTask.all(root: SjelPaths.vault, store: SjelPaths.records, app: SjelPaths.webApp)
        withAnimation(.snappy) { openTasks = tasks }
    }

    /// Sends what waits and names a change that the web app refused. Without a connection the copy stays.
    private static func refreshTaskRecords() async -> String? {
        guard let store = SjelPaths.records else { return nil }
        try? await store.refresh(.tasks)
        guard let problem = try? await store.problems().first(where: { $0.kind == .tasks }) else { return nil }
        try? await store.dismissProblem(problem.id)
        return "Not saved: \(problem.change.record.name). \(problem.message)"
    }

    /// Later today and tomorrow, after the event the hero card already shows.
    /// The coming events, without the one that has its own card.
    private func laterEvents(hidingHero: Bool) -> [UpcomingEventLeaveBy] {
        let hero = hidingHero ? heroEvent : nil
        return Array((agenda ?? []).filter { $0.startDate != hero?.startDate || $0.title != hero?.title }.prefix(3))
    }

    private func agendaCard(_ rest: [UpcomingEventLeaveBy]) -> some View {
        TodayPanel(rest.isEmpty ? "Today" : "Later", systemImage: "calendar", open: { onSelectTool(.calendarReview) }) {} content: {
            if !allDay.isEmpty {
                Text(allDay.joined(separator: " · ")).foregroundStyle(SjelText.secondary).lineLimit(1).help(allDay.joined(separator: "\n"))
            }
            ForEach(Array(rest.enumerated()), id: \.offset) { _, event in
                HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
                    Text(event.title).lineLimit(1)
                    if !event.location.isEmpty {
                        Text(event.location).foregroundStyle(SjelText.secondary).lineLimit(1).help(event.location)
                    }
                    Spacer(minLength: SjelSpacing.s)
                    Text(Self.shortTime(event.startDate)).font(.callout.monospacedDigit()).foregroundStyle(SjelText.secondary).fixedSize()
                }
            }
        }
        .accessibilityIdentifier("sjel.today.agenda")
    }

    func openFinance() { onSelectTool(.finance) }

    private func loadOverview() async {
        refreshing = true
        briefTask?.cancel()
        briefLoading = false
        briefText = ""
        let vaultRoot = SjelPaths.vault
        async let queue = DecisionQueueSnapshot.load(weekly: false)
        async let tasks = TodayTask.all(root: vaultRoot, store: SjelPaths.records, app: SjelPaths.webApp)
        let worker = Task.detached(priority: .utility) {
            let calendar = Calendar.current
            let endOfTomorrow = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: .now)) ?? .now
            let events = CommuteSnapshot.upcomingEvents(until: endOfTomorrow)
            return (events, CommuteSnapshot.allDayEvents())
        }
        let loaded = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        await trips.load(root: vaultRoot)
        let snapshot = await queue
        let tasksRead = await tasks
        guard !Task.isCancelled else { return }
        let events: [UpcomingEventLeaveBy]?
        (events, allDay) = loaded
        openTasks = tasksRead
        showTrips()
        (securitySummary, reviewSession, queueFacts) = (snapshot.security, snapshot.reviewSession, snapshot.facts)
        agenda = events
        nextAppointment = events?.first
        nextEventLeaveBy = events?.first { !$0.location.isEmpty }
        loadedAt = .now
        refreshing = false
        publishWidgetSnapshots()
        // The saved trip and tasks show above already. The homelab can take a while to answer.
        async let refusedTask = Self.refreshTaskRecords()
        await trips.refresh()
        let refused = await refusedTask
        guard !Task.isCancelled else { return }
        showTrips()
        await reloadTasks()
        if let refused { taskEditError = refused }
        publishWidgetSnapshots()
        if let next = [nextLeg?.time.starts, nextAppointment?.startDate].compactMap({ $0 }).min() {
            try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow + 1)))
            if !Task.isCancelled { refreshID += 1 }
        }
    }

    /// Takes the next leg from the shared trips. Returns whether it changed.
    @discardableResult private func showTrips() -> Bool {
        let leg = trips.legs.nextDeparture()
        guard leg != nextLeg else { return false }
        nextLeg = leg
        return true
    }

    private func loadPersonalDetails() async {
        let details = await Task.detached(priority: .utility) {
            (HealthSnapshotCache.load(), CommuteSnapshot.load())
        }.value
        guard !Task.isCancelled else { return }
        (healthSummary, commuteSnapshot) = details
        publishWidgetSnapshots()
    }

    private func publishWidgetSnapshots() {
        let moments = MomentComposer.compose(momentContext)
        let items = moments.prefix(5).map { moment in
            SjelTodaySnapshot.Item(
                id: String(describing: moment.id),
                title: moment.title,
                detail: moment.detail,
                symbol: Self.widgetSymbol(for: moment.kind),
                routeURL: moment.route?.url.absoluteString,
                isLead: moment.prominence == .lead
            )
        }
        let daily = DecisionQueue.daily(queueItems, snoozed: activeSnoozedIDs)
        let todayStart = Calendar.current.startOfDay(for: .now)
        let shownTasks = visibleTasks
        let todaySnap = SjelTodaySnapshot(
            updatedAt: .now,
            items: items,
            openTasksCount: shownTasks.count,
            overdueTasksCount: shownTasks.count { ($0.due ?? .distantFuture) < todayStart },
            decisionsCount: daily.reduce(0) { $0 + $1.count },
            decisionsUrgent: daily.contains(where: \.urgent),
            nextEventTitle: heroEvent?.title,
            nextEventTime: heroEvent?.startDate
        )

        let rest = RestSummary.make(history: sleep.history, health: healthSummary)
        let recentHours = sleep.history.suffix(7).compactMap { record -> Double? in
            let end = record.wake ?? record.stoppedAt
            let start = record.onset ?? record.bedtime
            let hours = end.timeIntervalSince(start) / 3600.0
            return hours > 0.5 && hours < 16 ? hours : nil
        }
        let sleepSnap = SjelSleepSnapshot(
            updatedAt: .now,
            lastNightHours: rest?.lastNightHours,
            weekAverageHours: rest?.weekAverageHours,
            recoveryScore: healthSummary?.recoveryScore,
            recoveryState: healthSummary?.recoveryState.rawValue,
            circadianPhase: soundscape.circadianPhaseName,
            isNightActive: sleep.phase != .idle,
            wakeTarget: sleep.plan?.target,
            recentNightHours: recentHours,
            insight: healthSummary?.adaptiveInsight
        )

        var tripSnap = SjelTripSnapshot(
            commuteSummary: commuteSnapshot?.recommended?.name,
            commuteDurationMin: commuteSnapshot?.recommended?.p90Min,
            note: commuteSnapshot?.closedRoad.map { "\($0.shortName) closed" }
        )
        tripSnap.show(nextLeg)
        let finalTrip = tripSnap

        Task.detached(priority: .utility) {
            todaySnap.save()
            sleepSnap.save()
            finalTrip.save()
        }
    }

    private static func widgetSymbol(for kind: Moment.Kind) -> String {
        switch kind {
        case .departure, .trip: "tram.fill"
        case .event: "calendar"
        case .windDown: "moon.stars.fill"
        case .focus: "timer"
        case .playing: "waveform"
        case .tasks: "checklist"
        case .decisions, .decisionsUnknown: "bell.badge"
        case .access: "lock"
        case .homelab: "server.rack"
        case .recovery: "bed.double"
        case .earlyStart: "alarm"
        case .week: "chart.bar"
        }
    }

}

#if DEBUG
/// Synthetic facts for snapshot tests. The app never uses it.
struct TodayFixture {
    var queueFacts = DecisionQueue.Facts()
    var trip: BookedLeg?
    /// The shared trips instead of `trip`.
    var trips: TripModel?
    var agenda: [UpcomingEventLeaveBy] = []
    var allDay: [String] = []
    var tasks: [TodayTask] = []
    var reminders: [TodayReminder] = []
    var musicBatch: MusicBatch?
    var musicPhase: MusicBatch.Phase?
    var backgroundTasks: [BackgroundTask] = []
    var brief = ""
    var health: HealthSleepSummary?
}

extension TodayDashboardView {
    /// A dashboard that already holds its facts. Only `onSelectTool` reports back.
    init(fixture: TodayFixture, soundscape: SoundscapePlayer, sleep: SleepCycleController, finance: FinanceOverviewStore,
         onSelectTool: @escaping (SjelTool) -> Void = { _ in }) {
        self.init(
            soundscape: soundscape, sleep: sleep, sony: SonyHeadphonesController(watchesBluetooth: false),
            updater: AppUpdateChecker(willRelaunch: { _ in }), onSelectTool: onSelectTool, onOpenSleep: {}, onOpenMusicQueue: {},
            onOpenActions: {}, onOpenWeeklySweep: {}, onPopOutSoundscape: {}, finance: finance,
            trips: fixture.trips ?? TripModel(store: nil)
        )
        _loadedAt = State(initialValue: .now)
        _queueFacts = State(initialValue: fixture.queueFacts)
        _nextLeg = State(initialValue: fixture.trip.map { TripLeg($0) } ?? fixture.trips?.legs.nextDeparture())
        _agenda = State(initialValue: fixture.agenda)
        _allDay = State(initialValue: fixture.allDay)
        _nextAppointment = State(initialValue: fixture.agenda.first)
        _nextEventLeaveBy = State(initialValue: fixture.agenda.first { !$0.location.isEmpty })
        _openTasks = State(initialValue: fixture.tasks)
        _reminders = State(initialValue: fixture.reminders)
        _remindersAccess = State(initialValue: .granted)
        _musicBatch = State(initialValue: fixture.musicBatch)
        _musicPhase = State(initialValue: fixture.musicPhase)
        _backgroundTasks = State(initialValue: fixture.backgroundTasks)
        _briefText = State(initialValue: fixture.brief)
        _healthSummary = State(initialValue: fixture.health)
    }
}
#endif

/// `UndoManager` needs a reference target. Today's undo closures capture the view's state instead.
final class TaskUndoTarget {}
