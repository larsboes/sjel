import Foundation
#if canImport(EventKit)
import EventKit
#endif

/// Reads the first event that I must be ready for. Skips all-day events, events shown as free,
/// and events I declined. API: EventKit `requestFullAccessToEvents` (iOS 17, macOS 14).
enum MorningCalendarReader {
    struct NoAccess: Error {}

    @MainActor
    static func firstEvent(from start: Date, to end: Date) async throws -> MorningEvent? {
        SoundscapeStorage.checkNotTesting("EventKit calendar")
        #if canImport(EventKit)
        let store = EKEventStore()
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            break
        case .notDetermined:
            guard try await store.requestFullAccessToEvents() else { throw NoAccess() }
        default:
            throw NoAccess()
        }
        guard start < end else { return nil }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { event in
                !event.isAllDay && event.availability != .free && event.startDate >= start
                    && !(event.attendees ?? []).contains { $0.isCurrentUser && $0.participantStatus == .declined }
            }
            .min { $0.startDate < $1.startDate }
            .map { MorningEvent(title: $0.title ?? "Event", start: $0.startDate) }
        #else
        return nil
        #endif
    }
}
