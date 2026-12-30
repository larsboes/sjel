#if canImport(EventKit)
import SwiftUI

/// Finds a free time for a task and puts it into a calendar. Nothing is written before **Add**.
public struct SlotSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("sjel.plan.calendar") private var calendarID = ""
    @State private var minutes: Int
    @State private var chosen: DateInterval?
    @State private var events: [TodayFeed.Event]?
    @State private var calendars: [CalendarOption] = []
    @State private var problem: String?
    @State private var knowsAccess = false
    let task: PlanTask
    let book: RecordBook
    let hour: Int

    public init(_ task: PlanTask, book: RecordBook, hour: Int) {
        (self.task, self.book, self.hour) = (task, book, hour)
        _minutes = State(initialValue: task.minutes ?? 30)
    }

    public var body: some View {
        let slots = events.map { FreeTime().offers($0, minutes: minutes, now: .now, limit: 8) }
        NavigationStack {
            SjelForm(hour: hour) {
                Section {
                    Text(task.title).font(.title3.weight(.semibold))
                    Stepper("Takes \(sjelDuration(minutes))", value: $minutes, in: 5...480, step: minutes < 60 ? 5 : 15)
                }
                if let slots {
                    Section("Free") {
                        if slots.isEmpty { Text("No free time of this length in the next 7 days").foregroundStyle(SjelText.secondary) }
                        ForEach(slots, id: \.self) { slot in
                            Button { chosen = slot } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(PlanDate.label(slot.start, now: .now)).font(.body.weight(.medium))
                                        Text("\(PlanDate.text(time: slot.start)) – \(PlanDate.text(time: slot.end))").font(.subheadline.monospacedDigit()).foregroundStyle(SjelText.secondary)
                                    }
                                    Spacer()
                                    if chosen == slot { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).fontWeight(.semibold) }
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(chosen == slot ? .isSelected : [])
                        }
                    }
                    if !calendars.isEmpty {
                        Section {
                            Picker("Calendar", selection: $calendarID) { ForEach(calendars) { Text("\($0.name) · \($0.account)").tag($0.id) } }
                        } footer: { Text("Others see the event when the calendar is shared.") }
                    }
                } else if knowsAccess {
                    Section {
                        if DeviceCalendar.shared.canAsk {
                            Button("Use My Calendars", systemImage: "calendar.badge.checkmark") { Task { await DeviceCalendar.shared.ask(); load() } }
                        } else { Text("Sjel has no access to your calendars. Allow it in the system settings.").foregroundStyle(SjelText.secondary) }
                    }
                }
                if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.primary) } }
            }
            .navigationTitle("Find Free Time")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Add") { add() }.disabled(chosen == nil || calendarID.isEmpty) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 560)
        #endif
        .task { load() }
        .onChange(of: minutes) { chosen = nil }
    }

    private func load() {
        events = DeviceCalendar.shared.events(days: 7)
        calendars = DeviceCalendar.shared.writable
        if !calendars.contains(where: { $0.id == calendarID }) {
            // Planned work has a calendar of its own when the owner made one.
            calendarID = (calendars.first { $0.name.lowercased() == "plan" } ?? calendars.first(where: \.isOn) ?? calendars.first)?.id ?? ""
        }
        knowsAccess = true
    }

    private func add() {
        guard let chosen else { return }
        do {
            let undo = try DeviceCalendar.shared.add(task.title, chosen, link: SjelRoute.task(task.id).url, to: calendarID)
            book.report("Planned \(PlanDate.label(chosen.start, now: .now)), \(PlanDate.text(time: chosen.start)): \(task.title)") { try await undo() }
            dismiss()
        } catch {
            problem = error.localizedDescription
            self.chosen = nil
            load()
        }
    }
}
#endif
