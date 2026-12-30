import SjelKit
import SoundscapeKit
import SwiftUI

/// The first tab. The first card says the next thing and has the only prominent button. Below it each subject keeps its place:
/// calendar, homelab, tasks, me, inbox. A tap opens a subject in place, and one card is open at a time.
/// `TodayBoard` decides what each place says.
struct TodayView: View {
    @Environment(Vault.self) private var vault
    @Environment(SjelPreferencesStore.self) private var preferences: SjelPreferencesStore?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Environment(PlanBooks.self) private var plan
    let soundscape: SoundscapePlayer
    let sleep: SleepCycleController
    let reflect: ReflectStore
    let contents: VaultContents
    let board: (Date) -> TodayBoard
    let ticks: TaskTicks
    let answers: DecisionAnswers
    /// False until the trips were read once.
    let knowsTrips: Bool
    /// The last Today, for the time until the trips are read.
    let saved: SjelTodaySnapshot?
    @Binding var completedMode: SoundscapeMode?
    @Binding var picking: Bool
    @Binding var page: TodayListView.Page?
    var sleepNeed = MomentComposer.sleepNeedHours
    var cards: [CardSpec] = []
    var onCardAction: (CardSpec.ActionRef, CardSpec) -> Void = { _, _ in }
    let open: (SjelRoute) -> Void
    let present: (AppSheet) -> Void
    let refresh: () async -> Void

    /// Nil while the first card is open.
    @State private var area: TodayArea?
    @State private var showsInbox = false
    @State private var refreshes = 0
    @Namespace private var zoom

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = TodayClock.now(context.date), board = board(now)
            ScrollViewReader { scroll in
                ScrollView {
                    let density = preferences?.value.density ?? .comfortable
                    VStack(alignment: .leading, spacing: density.cardSpacing) {
                        if vault.root != nil { stateLine(board) }
                        lead(board, now: now)
                        adaptiveBrief(board)
                        ForEach(cards) { card in
                            SjelCardSpecView(card: card) { action in
                                onCardAction(action, card)
                            }
                        }
                        if board.lead.moment?.kind != .event { calendarTile(board, now: now) }
                        TodayPair(isOpen: area == .homelab || area == .tasks) {
                            homelabTile(board)
                            tasksTile(board)
                        }
                        TodayPair(isOpen: area == .me || area == .inbox) {
                            meTile(board, now: now)
                            inboxTile
                        }
                    }
                    .padding(.horizontal, density.cardPadding)
                    .padding(.vertical, SjelSpacing.s)
                    .animation(reduceMotion ? nil : .smooth, value: board)
                }
                // The card above closes, so the open one can move out of view.
                .onChange(of: area) { _, area in
                    if let area { withAnimation(reduceMotion ? nil : SjelMotion.open) { scroll.scrollTo(area) } }
                }
            }
            .safeAreaInset(edge: .bottom) { TaskTickBar(ticks: ticks) }
            .sjelBackdrop(hour: Calendar.current.component(.hour, from: now),
                          minute: Calendar.current.component(.minute, from: now), date: now)
            .navigationTitle("Today")
            .navigationDestination(item: $page) { page in
                TodayListView(page: page, board: board, now: now, ticks: ticks, answers: answers, refresh: refresh)
                    .navigationTransition(.zoom(sourceID: page, in: zoom))
            }
            .navigationDestination(isPresented: $showsInbox) { InboxTriageView() }
        }
        .toolbarTitleDisplayMode(.inlineLarge)
        .toolbar {
            // A plain `navigationSubtitle` keeps the system grey, which is too faint on the backdrop.
            ToolbarItem(placement: .largeSubtitle) {
                Text(TodayClock.now().formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(.subheadline).foregroundStyle(SjelText.secondary)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                CaptureMenu(present: present)
                Button("Settings", systemImage: "gearshape") { present(.settings) }
                    .accessibilityIdentifier("sjel.ios.settings")
            }
        }
        .refreshable {
            await refresh()
            refreshes += 1
        }
        // A finished session asks for a check-in.
        .onChange(of: completedMode, initial: true) { _, mode in if mode != nil { show(.me) } }
        .sensoryFeedback(.success, trigger: refreshes)
        .sensoryFeedback(.success, trigger: reflect.latestEntry()?.id) { old, new in new != nil && old != new }
    }

    private func show(_ next: TodayArea?) {
        withAnimation(SjelMotion.resolve(SjelMotion.open, reduceMotion: reduceMotion)) { area = next }
    }

    // MARK: - First card

    @ViewBuilder private func lead(_ board: TodayBoard, now: Date) -> some View {
        if vault.root == nil {
            hero(caption: "Set up", symbol: "folder", title: "Choose your vault",
                 detail: vault.lastError ?? "Trips, notes and rooms live in your vault folder in iCloud Drive.",
                 action: LeadAction(title: "Choose Vault") { picking = true })
        } else if !knowsTrips, board.lead.moment?.prominence != .lead, let saved, let item = saved.items.first(where: \.isLead) {
            hero(caption: "As of \(saved.updatedAt.formatted(date: .abbreviated, time: .shortened))", symbol: item.symbol, title: item.title, detail: item.detail)
        } else if let moment = board.lead.moment {
            if moment.kind == .event {
                let start = board.allEvents.first { !$0.allDay && $0.start >= now }?.start.formatted(date: .omitted, time: .shortened)
                hero(caption: "Next", symbol: moment.kind.symbol, title: board.lead.title, detail: board.lead.detail,
                     short: [start, board.lead.title].compactMap(\.self).joined(separator: "  "), page: .calendar) { dayRows(board, now: now) }
            } else {
                hero(caption: moment.kind.caption, symbol: moment.kind.symbol, title: board.lead.title, detail: board.lead.detail, action: action(moment, board: board))
                    .id(moment.kind)
            }
        } else if let journey = board.lead.journey {
            hero(caption: "Next trip · \(when(journey.departs, now: now))", symbol: "tram.fill", title: board.lead.title, detail: board.lead.detail,
                 action: LeadAction(title: "Open Travel") { open(.transit) })
        } else {
            hero(caption: "Today", symbol: "sun.max", title: board.lead.title, detail: board.lead.detail)
        }
    }

    /// One quiet line highlighting what genuinely needs attention right now. Silent when all is calm.
    @ViewBuilder private func adaptiveBrief(_ board: TodayBoard) -> some View {
        let urgent = board.needs.count { $0.urgent }
        let due = board.tasks.count { $0.due == .today || $0.due == .overdue }
        let needs = board.needsTrust == .current && board.lead.moment?.kind != .decisions && urgent > 0
        let tasks = board.tasksTrust == .current && board.lead.moment?.kind != .tasks && due > 0
        let parts = [needs ? "\(urgent) urgent" : nil, tasks ? "\(due) due" : nil].compactMap { $0 }
        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(.footnote.weight(.medium))
                .foregroundStyle(SjelText.secondary)
                .padding(.horizontal, SjelSpacing.xs)
                .accessibilityIdentifier("sjel.today.brief")
        }
    }

    /// Says once why the homelab's data is missing, or how old it is.
    @ViewBuilder private func stateLine(_ board: TodayBoard) -> some View {
        let old = board.age.map { age in
            let time = age.time.map(Self.time) ?? "an unknown time"
            return age.places.isEmpty ? "As of \(time)" : "\(age.places.formatted(.list(type: .and))) as of \(time)"
        }
        let text = [board.notice?.text, old].compactMap(\.self).joined(separator: " ")
        if !text.isEmpty {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: SjelSpacing.xs)) : AnyLayout(HStackLayout(spacing: SjelSpacing.s))
            layout {
                Text(text).font(.subheadline).foregroundStyle(SjelText.secondary).frame(maxWidth: .infinity, alignment: .leading)
                if board.notice?.canRetry == true {
                    Button("Try Again") { Task { await refresh() } }
                        .font(.subheadline.weight(.semibold)).buttonStyle(.borderless).frame(minHeight: 44)
                        .accessibilityIdentifier("sjel.today.retry")
                }
            }
            .padding(.horizontal, SjelSpacing.xs)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("sjel.today.notice")
        }
    }

    private static func time(_ time: Date) -> String {
        Calendar.current.isDate(time, inSameDayAs: TodayClock.now()) ? time.formatted(date: .omitted, time: .shortened)
            : time.formatted(.dateTime.day().month(.abbreviated))
    }

    private struct LeadAction {
        let title: String
        let run: () -> Void
    }

    private func action(_ moment: Moment, board: TodayBoard) -> LeadAction? {
        switch moment.kind {
        // The card holds the rest of the day and opens the calendar.
        case .event: return nil
        case .decisions, .decisionsUnknown: return LeadAction(title: "Show What Needs You") { page = .needs }
        case .tasks:
            guard let url = board.tasks.first?.task.url else { return LeadAction(title: "Show Tasks") { page = .tasks } }
            return LeadAction(title: "Open the Note") { openURL(url) }
        default:
            if let action = moment.action { return LeadAction(title: action.title) { open(action.route) } }
            return moment.route.map { route in LeadAction(title: moment.kind.openTitle) { open(route) } }
        }
    }

    /// Open until another card opens. Closed, it keeps one line. A tap on the open card shows its page.
    private func hero(caption: String, symbol: String, title: String, detail: String?, short: String? = nil, action: LeadAction? = nil,
                      page: TodayListView.Page? = nil, @ViewBuilder rows: () -> some View = { EmptyView() }) -> some View {
        let isOpen = area == nil
        return VStack(alignment: .leading, spacing: SjelSpacing.l) {
            Button {
                if !isOpen { show(nil) } else if let page { self.page = page }
            } label: {
                VStack(alignment: .leading, spacing: isOpen ? SjelSpacing.xs : 3) {
                    HStack {
                        TodayCaption(title: caption, symbol: symbol)
                        Spacer(minLength: 0)
                        if !isOpen { SjelFold(isOpen: false) } else if page != nil { SjelChevron() }
                    }
                    Text(isOpen ? title : short ?? title)
                        .font(isOpen ? .largeTitle.bold() : .title3.weight(.semibold)).foregroundStyle(.primary)
                        .contentTransition(.numericText()).lineLimit(4).padding(.top, isOpen ? SjelSpacing.xs : 0)
                    if isOpen, let detail, !detail.isEmpty {
                        Text(detail).font(.title3).foregroundStyle(SjelText.secondary).contentTransition(.numericText())
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(.rect)
            }
            .buttonStyle(SjelPress())
            .allowsHitTesting(!isOpen || page != nil)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .accessibilityIdentifier("sjel.today.lead")
            if isOpen {
                rows().transition(.opacity)
                if let action {
                    Button(action: action.run) { Text(action.title).font(.headline).padding(.horizontal, SjelSpacing.s) }
                        .buttonStyle(.sjelProminent)
                        .buttonBorderShape(typeSize.isAccessibilitySize ? .roundedRectangle(radius: SjelRadius.card) : .capsule)
                        .controlSize(.large)
                        .accessibilityIdentifier("sjel.today.leadAction")
                }
            }
        }
        .padding(isOpen ? 20 : SjelSpacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sjelTileSurface(isOpen: isOpen)
        .modifier(ZoomSource(page: page, space: zoom))
    }

    // MARK: - Calendar and trips

    /// The next events and the next booked journey, by time. A journey on a later day comes last.
    private func dayRows(_ board: TodayBoard, now: Date) -> some View {
        let events = board.events.prefix(3), journey = board.journey
        let before = events.count { event in event.allDay || journey.map { event.start <= $0.departs } ?? true }
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(events.prefix(before).enumerated()), id: \.offset) { TodayEventRow(event: $1, now: now) }
            if let journey, before < events.count { journeyRow(journey, now: now) }
            ForEach(Array(events.dropFirst(before).enumerated()), id: \.offset) { TodayEventRow(event: $1, now: now) }
            if board.events.count > 3 {
                Text("\(board.events.count - 3) more").font(.subheadline).foregroundStyle(SjelText.secondary)
            }
            if let journey, before == events.count { journeyRow(journey, now: now) }
        }
    }

    private func journeyRow(_ journey: TodayBoard.Journey, now: Date) -> some View {
        let isToday = Calendar.current.isDate(journey.departs, inSameDayAs: now), isSoon = journey.departs.timeIntervalSince(now) < 6 * 86_400
        // The column holds one short word. Travel has the time of a later day.
        let when = isToday ? journey.departs.formatted(date: .omitted, time: .shortened)
            : journey.departs.formatted(isSoon ? .dateTime.weekday(.abbreviated) : .dateTime.day().month(.abbreviated))
        return Button { open(.transit) } label: {
            TodayDayRow(when: when, title: "\(journey.origin) → \(journey.destination)", symbol: "tram.fill")
        }
        .buttonStyle(SjelPress())
        .accessibilityIdentifier("sjel.today.trip")
    }

    @ViewBuilder private func calendarTile(_ board: TodayBoard, now: Date) -> some View {
        let first = board.events.first
        // The first card already says that nothing is left.
        if first != nil || board.journey != nil || !board.eventsTrust.isKnown || board.lead.moment != nil || board.lead.isUnknown {
            // A journey speaks for the day when it comes before the first event.
            let journey = board.journey.flatMap { next in
                first.map { !$0.allDay && next.departs < $0.start } ?? board.eventsTrust.isKnown ? next : nil
            }
            let value = journey.map { "\(when($0.departs, now: now))  \($0.destination)" }
                ?? first.map { "\($0.allDay ? "All day" : $0.start <= now ? "Now" : $0.start.formatted(date: .omitted, time: .shortened))  \($0.title)" }
                ?? (board.eventsTrust.isKnown ? "No more events today" : unknownText(board.eventsTrust, board))
            tile(.calendar, title: first == nil && journey != nil ? "Next trip" : "Calendar", symbol: first == nil && journey != nil ? "tram.fill" : "calendar", value: value,
                 isKnown: first != nil || board.eventsTrust.isKnown) {
                dayRows(board, now: now)
                TodayMore(title: "Open Calendar", id: "sjel.today.calendar.all") { page = .calendar }
            }
            .matchedTransitionSource(id: TodayListView.Page.calendar, in: zoom)
        }
    }

    private func tile(_ area: TodayArea, title: String, symbol: String, value: String, isKnown: Bool = true, warns: Bool = false,
                      @ViewBuilder items: () -> some View) -> some View {
        TodayTile(title: title, symbol: symbol, value: value, isKnown: isKnown, warns: warns, isOpen: self.area == area,
                  id: "sjel.today.\(area.rawValue)", toggle: { show(self.area == area ? nil : area) }, items: items)
            .id(area)
    }

    /// With a notice the reason is already on the screen.
    private func unknownText(_ trust: TodayBoard.Trust, _ board: TodayBoard) -> String {
        guard board.notice == nil, case .unknown(let reason) = trust else { return "Unknown" }
        return reason
    }

    /// `09:40` today, `Tue 09:40` in the next days, else the date.
    private func when(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current, time = date.formatted(date: .omitted, time: .shortened)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        return switch days {
        case ...0: time
        case 1...6: "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
        default: date.formatted(.dateTime.day().month(.abbreviated))
        }
    }

    // MARK: - Homelab and tasks

    /// What needs the owner comes first, then the state of the machines.
    private func homelabTile(_ board: TodayBoard) -> some View {
        // The first card already names one of them.
        let count = board.needsCount - (board.lead.moment?.kind == .decisions ? 1 : 0), state = board.homelab
        let isUnknown = count <= 0 && state.level != .attention && (!board.needsTrust.isKnown || state.level == .unknown)
        let value = count > 0 ? (count == 1 ? "1 needs you" : "\(count) need you")
            : isUnknown ? unknownText(board.needsTrust, board) : state.title
        return tile(.homelab, title: "Homelab", symbol: "server.rack", value: value, isKnown: !isUnknown,
                    warns: board.nextNeed?.urgent == true || state.level == .attention) {
            ForEach(board.needs.prefix(3)) { need in
                TodayItem(title: need.title, detail: need.detail, warning: need.urgent ? "Urgent" : nil)
            }
            if board.needsCount > 0 {
                TodayMore(title: "What Needs You", id: "sjel.today.needs.all") { page = .needs }
                    .matchedTransitionSource(id: TodayListView.Page.needs, in: zoom)
            }
            if count > 0 || !state.detail.isEmpty { TodayItem(title: state.title, detail: state.detail) }
            TodayMore(title: "Open Homelab", id: "sjel.ios.homelab") { present(.homelab) }
        }
    }

    /// The next step of each goal in focus that the rows above do not show.
    private func focusSteps(besides shown: [TodayFeed.Task]) -> [LifeGoal] {
        LifeGoals(plan.goals.records, tasks: plan.tasks.records).focus.filter { goal in goal.next.map { step in !shown.contains { $0.record == step.id } } ?? false }
    }

    private func tasksTile(_ board: TodayBoard) -> some View {
        let overdue = board.tasks.count { $0.due == .overdue }, today = board.tasks.count { $0.due == .today }
        let isKnown = board.tasksTrust.isKnown
        let value = !isKnown ? unknownText(board.tasksTrust, board) : overdue > 0 ? "\(overdue) overdue" : today > 0 ? "\(today) due today"
            : board.tasksCount == 0 ? "None" : "\(board.tasksCount) open"
        return tile(.tasks, title: "Tasks", symbol: "checklist", value: value, isKnown: isKnown, warns: overdue > 0) {
            ForEach(board.tasks.prefix(3)) { row in
                let isOverdue = row.due == .overdue
                TaskTickRow(task: row.task, ticks: ticks) {
                    TodayItem(title: row.task.title, detail: ([row.task.project] + (row.due == .today ? ["Today"] : [])).joined(separator: " · "),
                              warning: isOverdue ? "Overdue" : nil, action: row.task.url.map { url in { openURL(url) } })
                }
            }
            ForEach(focusSteps(besides: board.tasks.prefix(3).map(\.task))) { goal in
                if let step = goal.next {
                    let task = TodayFeed.Task(title: step.title, project: goal.title, url: URL(string: "https://sjel.invalid/tasks/\(step.id)"))
                    TaskTickRow(task: task, ticks: ticks) { TodayItem(title: step.title, detail: goal.title, action: { openURL(SjelRoute.task(step.id).url) }) }
                }
            }
            TodayMore(title: board.tasksCount > 3 ? "All \(board.tasksCount) Tasks" : "Open Tasks", id: "sjel.today.tasks.all") { page = .tasks }
        }
        .matchedTransitionSource(id: TodayListView.Page.tasks, in: zoom)
    }

    // MARK: - Inbox

    private var inboxTile: some View {
        let count = contents.inboxCount
        return tile(.inbox, title: "Inbox", symbol: "tray.fill", value: count.map { $0 == 0 ? "No notes" : $0 == 1 ? "1 note" : "\($0) notes" } ?? "Unknown",
                    isKnown: count != nil) {
            if count == nil, vault.root == nil {
                TodayItem(title: "Choose your vault first")
            } else if let title = contents.newestInboxTitle {
                TodayItem(title: title, detail: "Newest")
            } else if count == 0 {
                // The quick captures are in a note of their own, so the inbox is not proven empty.
                TodayItem(title: "Quick captures are not counted")
            }
            TodayMore(title: "Open Inbox", id: "sjel.today.inbox.all") { showsInbox = true }
        }
    }

    // MARK: - Sleep and check-in

    private func meTile(_ board: TodayBoard, now: Date) -> some View {
        let rest = RestSummary.make(history: sleep.history, health: soundscape.healthSummary, now: now)
        let hours = rest?.lastNightHours ?? rest?.weekAverageHours, latest = reflect.latestEntry()
        // In the evening the day is worth a word.
        let asks = completedMode != nil || (Calendar.current.component(.hour, from: now) >= 18 && latest.map { !Calendar.current.isDate($0.date, inSameDayAs: now) } ?? true)
        let slept = hours.map { rest?.lastNightHours == nil ? "\(Self.hours($0)) a night" : "Slept \(Self.hours($0))" }
        let value = asks ? "Check in" : board.rest?.title ?? slept ?? "How are you?"
        return tile(.me, title: "Me", symbol: "heart.fill", value: value) {
            VStack(alignment: .leading, spacing: SjelSpacing.m) {
                if let mode = completedMode {
                    Text("Finished \(mode.title). Check in while it is fresh.").font(.subheadline).foregroundStyle(SjelText.secondary)
                } else if let latest {
                    Text("\(latest.mood.title) at \(latest.date.formatted(date: .omitted, time: .shortened))").font(.subheadline).foregroundStyle(SjelText.secondary)
                }
                moods(latest: latest?.mood)
            }
            .padding(.bottom, SjelSpacing.s)
            if let slept {
                HStack(alignment: .bottom) {
                    let week = rest?.lastNightHours == nil ? nil : rest?.weekAverageHours.map { "\(Self.hours($0)) a night this week" }
                    // The value above can already say the last night.
                    TodayItem(title: value == slept ? week ?? "This week" : slept, detail: value == slept ? nil : week)
                    let nights = nights(at: now)
                    if nights.count > 1 { TodayNights(hours: nights, need: sleepNeed) }
                }
                .padding(.bottom, SjelSpacing.xs)
            }
            if hours == nil, board.rest == nil {
                TodayMore(title: "Connect Apple Health", id: "sjel.today.sleep") { present(.settings) }
            } else {
                TodayMore(title: "Open Sleep", id: "sjel.today.sleep") { open(.sleep) }
            }
            TodayMore(title: "Open Journal and Study", id: "sjel.today.reflect") { open(.reflect) }
        }
    }

    /// The logged nights of the last week, the oldest first.
    private func nights(at now: Date) -> [Double] {
        let calendar = Calendar.current, overnight = sleep.history.filter { $0.sessionKind == .overnight }
        // One bar for each day, also when a night was logged twice.
        return (0..<7).reversed().compactMap { daysAgo in
            guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: now) else { return nil }
            return overnight.filter { calendar.isDate($0.stoppedAt, inSameDayAs: day) }.map(\.sleptHours).max()
        }
    }

    private static func hours(_ hours: Double) -> String {
        Duration.seconds((hours * 60).rounded() * 60).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
    }

    private func moods(latest: MoodLevel?) -> some View {
        let stacks = typeSize.isAccessibilitySize
        let layout = stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: SjelSpacing.s)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            ForEach(MoodLevel.allCases) { mood in
                Button {
                    completedMode = nil
                    present(.checkIn(mood))
                } label: { moodLabel(mood, isLatest: latest == mood, stacks: stacks) }
                    .buttonStyle(SjelPress())
                    .accessibilityLabel("Check in: \(mood.title)")
            }
        }
    }

    /// The circles lie on a tile, so they are a plain fill and not glass.
    @ViewBuilder private func moodLabel(_ mood: MoodLevel, isLatest: Bool, stacks: Bool) -> some View {
        let fill = isLatest ? AnyShapeStyle(Color.accentColor.opacity(0.25)) : AnyShapeStyle(.primary.opacity(0.06))
        if stacks {
            Label(mood.title, systemImage: mood.systemImage)
                .padding(.horizontal, SjelSpacing.l).padding(.vertical, SjelSpacing.s)
                .frame(minHeight: 44)
                .background(fill, in: .capsule)
        } else {
            VStack(spacing: 6) {
                Image(systemName: mood.systemImage).font(.title3).foregroundStyle(Color.accentColor).frame(width: 48, height: 48).background(fill, in: .circle)
                Text(mood.title).font(.footnote).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
    }
}

/// The card from which a page grows. Two cards never offer the same page at once.
private struct ZoomSource: ViewModifier {
    let page: TodayListView.Page?
    let space: Namespace.ID
    func body(content: Content) -> some View {
        if let page { content.matchedTransitionSource(id: page, in: space) } else { content }
    }
}
