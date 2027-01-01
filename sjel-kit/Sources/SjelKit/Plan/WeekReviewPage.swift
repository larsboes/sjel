import SwiftUI

/// The week in one look: what got done, then the few things that wait for a decision, each with its answer beside it.
public struct WeekReviewPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tasks: RecordBook
    let events: RecordBook
    let goals: [SharedRecord]
    let calendarEvents: [TodayFeed.Event]?
    let hours: SavedAnswerModel<PlanHours>?
    let hour: Int
    /// The other parts of the review that only one app has.
    let extra: AnyView?

    public init(tasks: RecordBook, events: RecordBook, goals: [SharedRecord] = [], calendarEvents: [TodayFeed.Event]?, hours: SavedAnswerModel<PlanHours>? = nil, hour: Int, extra: AnyView? = nil) {
        (self.tasks, self.events, self.goals, self.calendarEvents, self.hours, self.hour, self.extra) = (tasks, events, goals, calendarEvents, hours, hour, extra)
    }

    public var body: some View {
        let now = Date.now
        let review = WeekReview(tasks: tasks.records, events: events.records, calendarEvents: calendarEvents ?? [], hours: hours?.answer, now: now)
        SjelForm(hour: hour) {
            Section { headline(review) }
            let focus = LifeGoals(goals, tasks: tasks.records, now: now).focus
            if !focus.isEmpty {
                Section("In focus") {
                    ForEach(focus) { goal in
                        if let next = goal.next { decision(next.title, goal.title) { Button("Done") { move(next, .done) } } } else { text(goal.title, "No next step yet") }
                    }
                }
            }
            if !review.late.isEmpty {
                Section("Late") {
                    ForEach(review.late) { task in
                        decision(task.title, task.dueText(now) ?? "") {
                            Button("Done") { move(task, .done) }
                            Menu("Later", systemImage: "ellipsis.circle") {
                                Button("Tomorrow", systemImage: "sunrise") { postpone(task, 1) }
                                Button("Next Week", systemImage: "calendar") { postpone(task, 7) }
                                Button("Make an Idea", systemImage: "lightbulb") { move(task, .idea) }
                                Button("Cancel Task", systemImage: "xmark.circle") { move(task, .cancelled) }
                            }
                            .labelStyle(.iconOnly).menuIndicator(.hidden)
                        }
                    }
                }
            }
            if !review.undecided.isEmpty {
                Section("Go or not?") {
                    ForEach(review.undecided) { event in
                        HStack {
                            text(event.title, event.detail(now))
                            VerdictButtons(event: event) { verdict in
                                Task { await events.save(event.record, values: ["verdict": .text(verdict.rawValue)], done: "\(verdict.title): \(event.title)") }
                            }
                        }
                    }
                }
            }
            if !review.ideas.isEmpty {
                Section("Ideas") {
                    ForEach(review.ideas.prefix(5)) { idea in
                        decision(idea.title, idea.project) { Button("Make a Task") { move(idea, .open) } }
                    }
                    if review.ideas.count > 5 { Text("\(review.ideas.count - 5) more under Tasks").font(.footnote).foregroundStyle(SjelText.secondary) }
                }
            }
            if let extra { extra }
            if calendarEvents != nil { Section("Free time, 7 days") { free(review); EditHoursLink(hours: hours) } }
            if !review.done.isEmpty { Section("Done this week") { ForEach(review.done) { text($0.title, $0.closedOn.map { PlanDate.label($0, now: now) } ?? "") } } }
        }
        .buttonStyle(.borderless)
        .animation(reduceMotion ? nil : .smooth, value: review)
        .safeAreaBar(edge: .bottom) { if tasks.last != nil || tasks.problem != nil { RecordBookBar(tasks) } else { RecordBookBar(events) } }
        .task {
            async let one: Void = tasks.open()
            async let two: Void = events.open()
            _ = await (one, two)
        }
        // The Hours page can have changed them.
        .onAppear { Task { await hours?.refresh() } }
        .refreshable {
            await tasks.refresh()
            await events.refresh()
        }
        .navigationTitle("Week Review")
    }

    /// One sentence and a ring: the share of the open questions that are answered is not known, so it counts what got done.
    private func headline(_ review: WeekReview) -> some View {
        let open = review.late.count + review.undecided.count
        return HStack(spacing: SjelSpacing.l) {
            Text("\(review.done.count)").font(.system(size: 44, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(Color.accentColor).contentTransition(.numericText())
            VStack(alignment: .leading, spacing: 2) {
                Text("done this week").font(.headline)
                Text(open == 0 ? "Nothing waits for a decision" : "\(sjelCount(open, "decision")) left").font(.subheadline).foregroundStyle(SjelText.secondary)
            }
        }
        .padding(.vertical, SjelSpacing.xs)
        .accessibilityElement(children: .combine)
    }

    private func free(_ review: WeekReview) -> some View {
        let most = max(review.free.map(\.minutes).max() ?? 1, 1)
        return HStack(alignment: .bottom, spacing: SjelSpacing.s) {
            ForEach(review.free, id: \.day) { day, minutes in
                VStack(spacing: SjelSpacing.xs) {
                    Text(minutes >= 60 ? "\(minutes / 60)h" : "–").font(.caption2.monospacedDigit()).foregroundStyle(SjelText.secondary)
                    Capsule().fill(Color.accentColor.gradient.opacity(0.35 + 0.65 * Double(minutes) / Double(most))).frame(height: 8 + 56 * CGFloat(minutes) / CGFloat(most))
                    Text(day.formatted(.dateTime.weekday(.narrow))).font(.caption.weight(.medium)).foregroundStyle(SjelText.secondary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(day.formatted(.dateTime.weekday(.wide))): \(sjelDuration(minutes)) free")
            }
        }
        .frame(height: 104, alignment: .bottom)
        .padding(.vertical, SjelSpacing.xs)
    }

    private func text(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body.weight(.medium))
            if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(SjelText.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func decision(_ title: String, _ detail: String, @ViewBuilder _ buttons: () -> some View) -> some View {
        HStack(spacing: SjelSpacing.m) { text(title, detail); buttons().disabled(!tasks.isEditable) }
    }
    private func move(_ task: PlanTask, _ state: PlanTask.State) { Task { await tasks.move(task, to: state) } }
    private func postpone(_ task: PlanTask, _ days: Int) {
        Task { await tasks.postpone(task, to: Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.startOfDay(for: .now))!) }
    }
}
