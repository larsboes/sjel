#if canImport(EventKit)
import EventKit
import Foundation
import SwiftUI

/// The calendars of this device for Today and the widgets: every account in its Calendar app.
/// It adds an event only when the owner chose the slot, and never changes or deletes one.
/// The homelab's calendar counts only while the owner has not given access.
@MainActor
public final class DeviceCalendar {
    public static let shared = DeviceCalendar()
    /// The system posts it without details, while this object lives.
    public static let changed = Notification.Name.EKEventStoreChanged
    private let store = EKEventStore()

    public var canAsk: Bool { [.notDetermined, .writeOnly].contains(EKEventStore.authorizationStatus(for: .event)) }

    public func ask() async { _ = try? await store.requestFullAccessToEvents() }

    /// Today and tomorrow, so that a widget passes midnight without a new load. Nil without access. Never asks.
    /// Scheduling includes the destination even when hidden. Cancelled and declined events stay out.
    public func events(now: Date = .now, days: Int = 2, calendar: Calendar = .current, including destination: String? = nil) -> [TodayFeed.Event]? {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
        let start = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: days, to: start) else { return nil }
        let choice = CalendarChoice.load(including: destination)
        let found = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil)).filter(choice.shows)
        return TodayFeed.Event.inOrder(found.map { .init(title: $0.title ?? "Event", start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay) })
    }

    /// The next planned time of each task, by its ID. `SlotSheet` writes the link of the task into the event.
    /// Empty without access. It also reads hidden calendars, because planned work can have one of its own.
    public func plannedTasks(_ now: Date = .now, days: Int = 28, calendar: Calendar = .current) -> [String: Date] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess, let end = calendar.date(byAdding: .day, value: days, to: now) else { return [:] }
        let found = store.events(matching: store.predicateForEvents(withStart: now, end: end, calendars: nil)).filter { $0.status != .canceled }
        return Self.plannedTasks(found.map { ($0.url, $0.startDate, $0.endDate) }, now: now)
    }
    nonisolated static func plannedTasks(_ events: [(link: URL?, start: Date, end: Date)], now: Date) -> [String: Date] {
        events.reduce(into: [:]) { times, event in
            guard event.end > now, let link = event.link, case .task(let id) = SjelRoute(url: link) else { return }
            times[id] = min(times[id] ?? .distantFuture, event.start)
        }
    }

    /// Every calendar with its switch, by account. Empty without access.
    public var calendars: [CalendarOption] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let choice = CalendarChoice.load()
        return store.calendars(for: .event).map {
            CalendarOption(id: $0.calendarIdentifier, name: $0.title, account: $0.source?.title ?? "", color: Color(cgColor: $0.cgColor),
                           isOn: choice.shows($0.calendarIdentifier, isBirthdays: $0.type == .birthday))
        }
        .sorted { ($0.account, $0.name) < ($1.account, $1.name) }
    }

    /// The calendars that take a new event. A shared one is marked, because others see the event.
    public var writable: [CalendarOption] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let usual = store.defaultCalendarForNewEvents?.calendarIdentifier
        return store.calendars(for: .event).filter(\.allowsContentModifications).map {
            CalendarOption(id: $0.calendarIdentifier, name: $0.title, account: $0.source?.title ?? "", color: Color(cgColor: $0.cgColor), isOn: $0.calendarIdentifier == usual)
        }
        .sorted { ($0.account, $0.name) < ($1.account, $1.name) }
    }

    public enum AddFailure: LocalizedError, Equatable {
        case noAccess, noCalendar, taken(String)
        public var errorDescription: String? {
            switch self {
            case .noAccess: "Sjel has no access to your calendars."
            case .noCalendar: "This calendar takes no new events."
            case .taken(let title): "“\(title)” is at that time now. Choose another time."
            }
        }
    }

    /// Adds one event. It reads the calendars again right before, so a new event of another device is not overlooked.
    /// - Parameter force: adds it also beside another event, for something that has a fixed time.
    /// - Returns: the way back, which removes only this event.
    public func add(_ title: String, _ slot: DateInterval, allDay: Bool = false, place: String? = nil, link: URL? = nil, to id: String, force: Bool = false) throws -> @MainActor @Sendable () throws -> Void {
        store.refreshSourcesIfNecessary()
        guard let events = events(now: slot.start, days: 2, including: id) else { throw AddFailure.noAccess }
        if !force, !allDay, let taken = FreeTime.conflict(slot, in: events) { throw AddFailure.taken(taken.title) }
        guard let calendar = store.calendar(withIdentifier: id), calendar.allowsContentModifications else { throw AddFailure.noCalendar }
        let event = EKEvent(eventStore: store)
        (event.title, event.startDate, event.endDate, event.isAllDay, event.location, event.url, event.calendar) = (title, slot.start, slot.end, allDay, place, link, calendar)
        try store.save(event, span: .thisEvent, commit: true)
        let made = event.eventIdentifier
        return { [store] in
            guard let made, let event = store.event(withIdentifier: made) else { return }
            try store.remove(event, span: .thisEvent, commit: true)
        }
    }

    /// Today and the widgets then read again.
    public func show(_ id: String, _ isOn: Bool) {
        var choice = CalendarChoice.load()
        choice.shown[id] = isOn
        choice.save()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

public struct CalendarOption: Identifiable, Sendable {
    public let id, name, account: String
    public let color: Color
    public var isOn: Bool
}

/// The calendars that Today and the widgets show on this device. A calendar without a choice shows, except the birthdays.
public struct CalendarChoice: Codable, Equatable, Sendable {
    static let fileName = "calendars.json"
    var shown: [String: Bool] = [:]

    public static func load(customDirectory: URL? = nil, including destination: String? = nil) -> CalendarChoice {
        var choice = SjelWidgetStore.load(Self.self, fileName: fileName, fallback: CalendarChoice(), customDirectory: customDirectory)
        if let destination { choice.shown[destination] = true }
        return choice
    }

    func save(customDirectory: URL? = nil) {
        SjelWidgetStore.save(self, fileName: Self.fileName, widgetKinds: SjelWidgetStore.nowWidgetKinds, customDirectory: customDirectory)
    }

    func shows(_ id: String, isBirthdays: Bool) -> Bool { shown[id] ?? !isBirthdays }

    public func shows(_ event: EKEvent) -> Bool {
        guard let calendar = event.calendar, shows(calendar.calendarIdentifier, isBirthdays: calendar.type == .birthday) else { return false }
        return event.status != .canceled && !(event.attendees ?? []).contains { $0.isCurrentUser && $0.participantStatus == .declined }
    }
}

/// The switches for the settings of both apps, one section for each account.
public struct CalendarChoiceSections: View {
    @State private var calendars: [CalendarOption]

    public init() { _calendars = State(initialValue: DeviceCalendar.shared.calendars) }

    public var body: some View {
        let accounts = Dictionary(grouping: calendars.indices, by: { calendars[$0].account })
        ForEach(accounts.keys.sorted(), id: \.self) { account in
            Section(account) {
                ForEach(accounts[account] ?? [], id: \.self) { index in
                    Toggle(isOn: Binding(get: { calendars[index].isOn }, set: { isOn in
                        calendars[index].isOn = isOn
                        DeviceCalendar.shared.show(calendars[index].id, isOn)
                    })) {
                        Label { Text(calendars[index].name) } icon: { Image(systemName: "circle.fill").foregroundStyle(calendars[index].color) }
                    }
                }
            }
        }
        if calendars.isEmpty {
            Section { Text("Sjel has no access to your calendars.").foregroundStyle(SjelText.secondary) }
        }
    }
}
#endif
