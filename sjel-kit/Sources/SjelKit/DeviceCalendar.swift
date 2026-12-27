#if canImport(EventKit)
import EventKit
import Foundation
import SwiftUI

/// The calendars of this device for Today and the widgets: every account in its Calendar app. Reads only.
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
    /// Leaves out hidden calendars, cancelled events and the ones that the owner declined.
    public func events(now: Date = .now, calendar: Calendar = .current) -> [TodayFeed.Event]? {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
        let start = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 2, to: start) else { return nil }
        let choice = CalendarChoice.load()
        let found = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil)).filter(choice.shows)
        return TodayFeed.Event.inOrder(found.map { .init(title: $0.title ?? "Event", start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay) })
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

    public static func load(customDirectory: URL? = nil) -> CalendarChoice {
        SjelWidgetStore.load(Self.self, fileName: fileName, fallback: CalendarChoice(), customDirectory: customDirectory)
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
