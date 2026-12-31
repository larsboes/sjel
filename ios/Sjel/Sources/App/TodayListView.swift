import SjelKit
import SwiftUI

/// Everything of one place on Today. It reads the copy on the iPhone, so it also opens without a connection.
struct TodayListView: View {
    enum Page: String, Identifiable, Hashable {
        case calendar, needs, tasks
        var id: Self { self }
        var title: String {
            switch self {
            case .calendar: "Calendar"
            case .needs: "Needs You"
            case .tasks: "Tasks"
            }
        }
        /// The page of the web app that shows more of it.
        var web: SjelWebArea? {
            switch self {
            case .calendar: .calendar
            case .needs: nil
            case .tasks: .tasks
            }
        }
    }

    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let page: Page
    let board: TodayBoard
    let now: Date
    let ticks: TaskTicks
    let answers: DecisionAnswers
    let refresh: () async -> Void
    @State private var canAskForCalendar = DeviceCalendar.shared.canAsk

    var body: some View {
        if page == .tasks { PlanTasksPage(notes: AnyView(noteTasks)) } else { list }
    }

    /// The tasks that live in the notes of a project, from the homelab's copy.
    @ViewBuilder private var noteTasks: some View {
        let tasks = board.tasks.filter { $0.task.record == nil }
        if !tasks.isEmpty {
            Section("In project notes") { ForEach(tasks) { taskRow($0) } }
        }
        if ticks.last != nil || ticks.problem != nil { Section { TaskTickBar(ticks: ticks) }.listRowBackground(Color.clear).listRowInsets(EdgeInsets()) }
    }

    private func taskRow(_ row: TodayBoard.Task) -> some View {
        TaskTickRow(task: row.task, ticks: ticks) {
            self.row(row.task.title, detail: [row.task.project, row.task.doing ? "Doing" : nil, dueText(row.due)].compactMap(\.self).joined(separator: " · "),
                     warning: row.due == .overdue ? "Overdue" : nil, open: row.task.url)
        }
    }

    private var list: some View {
        List {
            Section { rows } footer: { footer }
            if page == .calendar, canAskForCalendar {
                Section {
                    Button("Use This iPhone’s Calendars", systemImage: "calendar.badge.checkmark") {
                        Task {
                            await DeviceCalendar.shared.ask()
                            canAskForCalendar = DeviceCalendar.shared.canAsk
                            await refresh()
                        }
                    }
                } footer: { Text("Shows every account in Calendar, also without a connection.") }
            }
            if let web = page.web {
                Section { NavigationLink { WebAreaPage(area: web) } label: { Label(web.title, systemImage: web.symbol) } }
            } else {
                Section { Button("Security", systemImage: "shield") { openURL(SjelRoute.mac(.security).url) } }
            }
        }
        .animation(reduceMotion ? nil : .smooth, value: board.tasks)
        .animation(reduceMotion ? nil : .smooth, value: board.needs)
        .safeAreaInset(edge: .bottom) {
            switch page {
            case .calendar: EmptyView()
            case .needs: DecisionAnswerBar(answers: answers, refresh: refresh)
            case .tasks: EmptyView()
            }
        }
        .scrollContentBackground(.hidden)
        .sjelBackdrop(hour: TodayClock.hour)
        .navigationTitle(page.title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await refresh() }
    }

    @ViewBuilder private var rows: some View {
        switch page {
        case .calendar: ForEach(Array(board.allEvents.enumerated()), id: \.offset) { TodayEventRow(event: $1, now: now) }
        case .needs: ForEach(board.needs) { need in
                VStack(alignment: .leading, spacing: SjelSpacing.s) {
                    row(need.title, detail: need.detail, warning: need.urgent ? "Urgent" : nil,
                        open: destination(need.kind))
                    if let question = need.question { DecisionAnswerButtons(decision: question, answers: answers, refresh: refresh) }
                }
            }
        case .tasks: EmptyView()
        }
        if isEmpty { Text(emptyText).foregroundStyle(SjelText.secondary) }
    }

    private func destination(_ kind: TodayBoard.Need.Kind) -> URL? {
        switch kind {
        case .decision: SjelRoute.mac(.security).url
        // Only the start page of the web app has this report, and no app shows that page.
        case .nightly: Vault.webApp.flatMap { URL(string: "/#nightly", relativeTo: $0)?.absoluteURL }
        }
    }

    @ViewBuilder private func row(_ title: String, detail: String, warning: String?, open: URL?) -> some View {
        let label = VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
            if let warning { Label(warning, systemImage: "exclamationmark.circle.fill").labelStyle(TodayWarningStyle()) }
            if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(SjelText.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        if let open {
            Button { openURL(open) } label: { label }.buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        } else {
            label.accessibilityElement(children: .combine)
        }
    }

    private func dueText(_ due: TodayBoard.Task.Due) -> String? {
        switch due {
        case .today: "Today"
        case .later(let date): date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        case .overdue, .none: nil
        }
    }

    private var trust: TodayBoard.Trust {
        switch page {
        case .calendar: board.eventsTrust
        case .needs: board.needsTrust
        case .tasks: board.tasksTrust
        }
    }

    private var isEmpty: Bool {
        switch page {
        case .calendar: board.allEvents.isEmpty
        case .needs: board.needs.isEmpty
        case .tasks: board.tasks.isEmpty
        }
    }

    private var emptyText: String {
        if case .unknown(let reason) = trust { return reason }
        return switch page {
        case .calendar: "No more events today"
        case .needs: "Nothing needs you"
        case .tasks: "No open tasks"
        }
    }

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            if case .old(let time) = trust { Text("As of \(time?.formatted(date: .abbreviated, time: .shortened) ?? "an unknown time")") }
            switch page {
            case .needs where board.needsCount > board.needs.count: Text("\(board.needsCount - board.needs.count) more in the web app")
            default: EmptyView()
            }
        }
        .font(.footnote)
    }
}
