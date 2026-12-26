import EventKit
import Foundation
import Testing
@testable import Sjel

enum CalendarReviewTests {
    @Test static func main() {
        testEventKitClassification()
        testReview()
        print("Passed calendar review range, grouping, duplicate, move preview, and synthetic EventKit tests (no live Calendar access).")
    }

    private static func testReview() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let afternoon = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 15))!
        let range = CalendarReview.window(from: afternoon, calendar: calendar)
        #expect(calendar.component(.hour, from: range.lowerBound) == 0)
        #expect(calendar.component(.hour, from: range.upperBound) == 0)
        #expect(calendar.dateComponents([.day], from: range.lowerBound, to: range.upperBound).day == 90)
        #expect(range.upperBound.timeIntervalSince(range.lowerBound) == 90 * 86_400 - 3_600)

        let personal = ReviewCalendar(id: "personal", title: "Personal", accountID: "google-1", account: "Google", writable: true)
        let travel = ReviewCalendar(id: "travel", title: "Travel", accountID: "google-1", account: "Google", writable: true)
        let readOnly = ReviewCalendar(id: "read-only", title: "Subscription", accountID: "google-1", account: "Google", writable: false)
        let otherAccount = ReviewCalendar(id: "other", title: "Travel", accountID: "google-2", account: "Google", writable: true)
        let start = range.lowerBound.addingTimeInterval(3_600)
        func event(_ id: String, _ title: String, in calendar: ReviewCalendar = personal,
                   shift: TimeInterval = 0, duration: TimeInterval = 3_600,
                   allDay: Bool = false, personalOneOff: Bool = true) -> ReviewEvent {
            let time = start.addingTimeInterval(shift)
            return ReviewEvent(id: .init(calendarID: calendar.id, itemID: id, occurrence: time),
                               title: title, start: time, end: time.addingTimeInterval(duration),
                               allDay: allDay, isPersonalOneOff: personalOneOff)
        }

        let copy1 = event("a", "Bahn  to Bonn")
        let copy2 = event("b", "BAHN to bonn", in: travel)
        let movable = event("c", "Bahn to Berlin")
        let otherTime = event("d", "Bahn to Bonn", shift: 60)
        let otherDuration = event("length", "Bahn to Bonn", duration: 3_540)
        let allDay = event("e", "Bahn to Bonn", allDay: true)
        let guestOrRecurring = event("f", "Bahn to Bonn", personalOneOff: false)
        let endsAtStart = event("past", "Bahn from yesterday", shift: -7_200)
        let startsAtEnd = event("future", "Bahn after range", shift: range.upperBound.timeIntervalSince(start))
        let overlapping = event("overlap", "Long event", shift: -7_200, duration: 18_000)
        let instant = event("instant", "Point event", shift: -3_600, duration: 0)
        let empty1 = event("empty1", " ")
        let empty2 = event("empty2", "")
        let recurringLater = event("f", "Bahn to Bonn", shift: 86_400, personalOneOff: false)
        let review = CalendarReview(range: range, calendars: [personal, travel, readOnly, otherAccount],
                                    events: [copy1, copy2, copy1, movable, otherTime, otherDuration, allDay, guestOrRecurring,
                                             endsAtStart, startsAtEnd, overlapping, instant, empty1, empty2, recurringLater])

        #expect(review.eventCount == 12)
        #expect(review.groups.count == 4)
        #expect(review.groups.first(where: { $0.id == personal.id })?.events.first?.id == overlapping.id)
        #expect(review.duplicates.count == 1)
        #expect(Set(review.duplicates[0].events.map(\.id)) == [copy1.id, copy2.id])
        #expect(review.destinations(from: personal.id).map(\.id) == [travel.id])
        #expect(review.destinations(from: readOnly.id).isEmpty)
        #expect(review.proposedMoves(from: personal.id, to: personal.id, titleContains: "Bahn").isEmpty)
        #expect(review.proposedMoves(from: personal.id, to: otherAccount.id, titleContains: "Bahn").isEmpty)
        #expect(review.proposedMoves(from: personal.id, to: readOnly.id, titleContains: "Bahn").isEmpty)
        #expect(review.proposedMoves(from: personal.id, to: travel.id, titleContains: "   ").isEmpty)
        #expect(review.proposedMoves(from: personal.id, to: travel.id, titleContains: "  bAHN ").map(\.id)
                        == [otherDuration.id, movable.id, allDay.id, otherTime.id])
    }

    private static func testEventKitClassification() {
        let store = EKEventStore()
        let event = EKEvent(eventStore: store)
        event.startDate = Date(timeIntervalSince1970: 1_800_000_000)
        event.endDate = event.startDate.addingTimeInterval(3_600)
        #expect(CalendarReviewReader.isPersonalOneOff(event))
        event.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil))
        #expect(!CalendarReviewReader.isPersonalOneOff(event))
        let id = UUID()
        let parameter = "calendar-sync-id=\(id)"
        let url = URL(string: "obsidian://open?vault=Vault&\(parameter)")
        #expect(CalendarReviewReader.vaultSourceID(from: url) == id)
        #expect(CalendarReviewReader.vaultSourceID(from: URL(string: "https://example.com/?\(parameter)")) == nil)
        #expect(CalendarReviewReader.vaultSourceID(from: URL(string: "obsidian://open?\(parameter)&\(parameter)")) == nil)
    }
}
