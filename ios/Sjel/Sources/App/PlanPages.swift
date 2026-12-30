import SjelKit
import SwiftUI

/// Tasks and ideas on the iPhone: the shared page with the tasks that still live in notes of a project.
struct PlanTasksPage: View {
    @Environment(PlanBooks.self) private var plan
    @Environment(Vault.self) private var vault
    var notes: AnyView?

    var body: some View {
        @Bindable var plan = plan
        TasksPage(plan.tasks, goals: plan.goals.records, hour: TodayClock.hour, chosen: $plan.chosenTask, note: { try vault.captureToInbox($0) },
                  slots: { AnyView(SlotSheet($0, book: plan.tasks, hour: TodayClock.hour)) }, extra: notes)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { PlanWeekPage() } label: { Label("Week Review", systemImage: "calendar.badge.checkmark") }.accessibilityIdentifier("sjel.tasks.week")
                }
            }
            .webPage(.tasks)
            .toolbarTitleDisplayMode(.inline)
            .task { await plan.goals.open() }
    }
}

struct PlanEventsPage: View {
    @Environment(PlanBooks.self) private var plan

    var body: some View {
        @Bindable var plan = plan
        EventsPage(plan.events, hour: TodayClock.hour, chosen: $plan.chosenEvent).toolbarTitleDisplayMode(.inline)
    }
}

struct PlanWeekPage: View {
    @Environment(PlanBooks.self) private var plan
    @State private var calendarEvents: [TodayFeed.Event]?

    var body: some View {
        WeekReviewPage(tasks: plan.tasks, events: plan.events, goals: plan.goals.records, calendarEvents: calendarEvents, hour: TodayClock.hour)
            .toolbarTitleDisplayMode(.inline)
            .task { calendarEvents = DeviceCalendar.shared.events(days: 7) }
    }
}

/// One field over the page, for a thought between two things.
struct QuickCaptureSheet: View {
    @Environment(PlanBooks.self) private var plan
    @Environment(Vault.self) private var vault
    @Environment(\.dismiss) private var dismiss
    @AppStorage("sjel.capture.draft") private var text = ""
    @State private var kind = PlanCapture.Kind.task
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            CaptureBar(text: $text, kind: $kind, startsFocused: true) { capture, kind in
                if kind == .note {
                    do { try vault.captureToInbox(text) } catch { problem = error.localizedDescription; return false }
                } else if await !plan.tasks.capture(capture, as: kind) {
                    problem = plan.tasks.problem
                    return false
                }
                dismiss()
                return true
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").font(.footnote).padding(.horizontal, SjelSpacing.l) }
        }
        .padding(SjelSpacing.l)
        .frame(maxHeight: .infinity, alignment: .top)
        // Room for the field and the chips of what it read. The sheet is glass at this height.
        .presentationDetents([.height(150)])
        .presentationDragIndicator(.hidden)
        .task { if !plan.tasks.isLoaded { await plan.tasks.open() } }
    }
}
