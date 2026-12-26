import EventKit
import Foundation

enum CalendarReviewReader {
    static func read() async throws -> CalendarReview {
        let store = try await authorizedStore(requestAccess: true)
        let range = CalendarReview.window(from: .now)
        let calendars = store.calendars(for: .event)
        let metadata = calendars.map(calendarInfo)
        guard !calendars.isEmpty else { return CalendarReview(range: range, calendars: [], events: []) }
        let predicate = store.predicateForEvents(
            withStart: range.lowerBound, end: range.upperBound, calendars: calendars
        )
        let events: [ReviewEvent] = store.events(matching: predicate).compactMap { event in
            guard let start = event.startDate, let end = event.endDate,
                  let calendar = event.calendar else { return nil }
            let occurrence: Date? = event.occurrenceDate
            return ReviewEvent(
                id: .init(calendarID: calendar.calendarIdentifier,
                          itemID: event.eventIdentifier ?? event.calendarItemIdentifier,
                          occurrence: occurrence ?? start),
                title: (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                start: start, end: end, allDay: event.isAllDay, isPersonalOneOff: isPersonalOneOff(event),
                vaultSyncID: vaultSourceID(from: event.url)
            )
        }
        return CalendarReview(range: range, calendars: metadata, events: events)
    }

    static func comparisonCalendars(requestAccess: Bool = false) async throws -> [ReviewCalendar] {
        let store = try await authorizedStore(requestAccess: requestAccess)
        return store.calendars(for: .event).map(calendarInfo).sorted {
            $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }
    }

    static func compareExports(_ files: [CalendarExportFile], calendarIDs: Set<String>) async throws -> [CalendarExportResult] {
        guard !calendarIDs.isEmpty else { throw CalendarExportError.selectCalendars }
        let events = try ICalendarExport.events(in: files)
        let store = try await authorizedStore(requestAccess: false)
        let calendars = store.calendars(for: .event).filter { calendarIDs.contains($0.calendarIdentifier) }
        guard Set(calendars.map(\.calendarIdentifier)) == calendarIDs else { throw CalendarExportError.unavailableCalendar }

        let valid = events.filter { $0.schedule != nil }
        let titles = Set(valid.map { CalendarReview.normalize($0.title) }.filter { !$0.isEmpty })
        let uids = Set(valid.compactMap(\.uid))
        var candidates: Set<CalendarExportCandidate> = []
        for range in CalendarExportComparison.queryDays(for: valid) {
            try Task.checkCancellation()
            let predicate = store.predicateForEvents(withStart: range.lowerBound, end: range.upperBound, calendars: calendars)
            for event in store.events(matching: predicate) where event.status != .canceled {
                let externalID = event.calendarItemExternalIdentifier
                let title = event.title ?? ""
                guard titles.contains(CalendarReview.normalize(title)) || externalID.map(uids.contains) == true,
                      let cal = event.calendar, let start = event.startDate, let end = event.endDate else { continue }
                candidates.insert(.init(calendarID: cal.calendarIdentifier,
                                        id: event.eventIdentifier ?? event.calendarItemIdentifier,
                                        externalID: externalID, title: title, start: start, end: end, allDay: event.isAllDay))
            }
        }
        return CalendarExportComparison.compare(events, with: Array(candidates))
    }

    private static func authorizedStore(requestAccess: Bool) async throws -> EKEventStore {
        let store = EKEventStore()
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            return store
        case .notDetermined, .writeOnly:
            if requestAccess, try await store.requestFullAccessToEvents() { return store }
            throw AccessError.unavailable
        default:
            throw AccessError.unavailable
        }
    }

    private static func calendarInfo(_ calendar: EKCalendar) -> ReviewCalendar {
        let source = calendar.source
        return ReviewCalendar(id: calendar.calendarIdentifier, title: calendar.title,
                              accountID: source?.sourceIdentifier ?? "", account: source?.title ?? "Unknown account",
                              writable: source != nil && calendar.allowsContentModifications && !calendar.isSubscribed)
    }

    static func vaultSourceID(from url: URL?) -> UUID? {
        guard let url, url.scheme == "obsidian", url.host == "open",
              let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let markers = fields.filter { $0.name == "calendar-sync-id" }
        guard markers.count == 1, let id = markers[0].value else { return nil }
        return UUID(uuidString: id)
    }

    static func isPersonalOneOff(_ event: EKEvent) -> Bool {
        let occurrence: Date? = event.occurrenceDate
        // EventKit can report the start as the occurrence date even for a one-off event.
        return !event.hasRecurrenceRules && !event.isDetached && (occurrence == nil || occurrence == event.startDate)
            && !event.hasAttendees && (event.organizer?.isCurrentUser ?? true) && event.status != .canceled
    }

    private enum AccessError: LocalizedError {
        case unavailable

        var errorDescription: String? {
            "Calendar access isn’t available. Allow Sjel full access in System Settings → Privacy & Security → Calendars, then try again."
        }
    }
}
