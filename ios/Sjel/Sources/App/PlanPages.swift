import RoomsKit
import RoomsUI
import SjelKit
import SwiftUI

/// Tasks and ideas on the iPhone: the shared page with the tasks that still live in notes of a project.
struct PlanTasksPage: View {
    @Environment(PlanBooks.self) private var plan
    @Environment(Vault.self) private var vault
    var notes: AnyView?

    var body: some View {
        @Bindable var plan = plan
        TasksPage(plan.tasks, goals: plan.goals.records, places: plan.places.records, projects: plan.projects, server: Vault.webApp, hour: TodayClock.hour, chosen: $plan.chosenTask, note: { try vault.captureToInbox($0) },
                  slots: { AnyView(SlotSheet($0, book: plan.tasks, hours: plan.hours, hour: TodayClock.hour)) }, extra: notes)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { PlanWeekPage() } label: { Label("Week Review", systemImage: "calendar.badge.checkmark") }.accessibilityIdentifier("sjel.tasks.week")
                }
            }
            .webPage(.tasks)
            .toolbarTitleDisplayMode(.inline)
            .task { await plan.goals.open() }
            .task { await plan.places.open() }
    }
}

struct PlanEventsPage: View {
    @Environment(PlanBooks.self) private var plan
    /// The event that the map showed.
    var opens: String?
    /// The map does not offer itself.
    var showsMap = true
    @Environment(\.openURL) private var openURL
    @Environment(TripModel.self) private var trips
    @State private var calendarEvents: [TodayFeed.Event]?

    var body: some View {
        @Bindable var plan = plan
        EventsPage(plan.events, hour: TodayClock.hour, chosen: $plan.chosenEvent,
                   facts: EventFacts(calendar: calendarEvents, trip: trips.trip?.plan, places: plan.places.records),
                   showOnMap: showsMap ? { openURL(SjelRoute.map(record: "event:\($0.id)").url) } : nil).toolbarTitleDisplayMode(.inline)
            .onAppear { if let opens { plan.chosenEvent = opens } }
            .onReceive(NotificationCenter.default.publisher(for: DeviceCalendar.changed)) { _ in readCalendar() }
            .task { readCalendar() }
            .task { await plan.places.open() }
    }

    private func readCalendar() { calendarEvents = DeviceCalendar.shared.events(days: EventFacts.days) }
}

struct PlanGoalsPage: View {
    @Environment(PlanBooks.self) private var plan
    @State private var planned: [String: Date] = [:]

    var body: some View {
        @Bindable var plan = plan
        GoalsPage(plan, hour: TodayClock.hour, chosen: $plan.chosenGoal, planned: planned,
                  slots: { AnyView(SlotSheet($0, book: plan.tasks, hours: plan.hours, hour: TodayClock.hour)) })
            .webPage(.life)
            .toolbarTitleDisplayMode(.inline)
            .onReceive(NotificationCenter.default.publisher(for: DeviceCalendar.changed)) { _ in readCalendar() }
            .task { readCalendar() }
    }

    private func readCalendar() { planned = DeviceCalendar.shared.plannedTasks() }
}

struct PlanOutfitsPage: View {
    @Environment(PlanBooks.self) private var plan
    @Environment(Vault.self) private var vault
    @State private var photos: ClothesPhotos?

    var body: some View {
        OutfitsPage(gear: vault.gear, book: plan.outfits, hour: TodayClock.hour, photograph: canPhotograph ? { start($0) } : nil)
            .fullScreenCover(item: $photos) { run in NavigationStack { ClothesPhotosView(photos: run) } }
            .environment(\.gearVaultAccess, vault.root)
            .toolbarTitleDisplayMode(.inline)
    }
}

private extension PlanOutfitsPage {
    /// The photos go into the vault.
    var canPhotograph: Bool { vault.root != nil }

    func start(_ pieces: [GearItem]) { photos = ClothesPhotos(pieces, vault: vault) }
}

struct PlanWeekPage: View {
    @Environment(PlanBooks.self) private var plan
    @State private var calendarEvents: [TodayFeed.Event]?

    var body: some View {
        WeekReviewPage(tasks: plan.tasks, events: plan.events, goals: plan.goals.records, calendarEvents: calendarEvents, hours: plan.hours, hour: TodayClock.hour)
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
