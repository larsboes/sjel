import Foundation
import Testing
@testable import SjelKit

@Suite struct PlanCaptureTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()
    /// A Wednesday, 14:00.
    static let now = PlanDate.moment("2027-01-06T14:00", calendar)!

    private func read(_ text: String, ignoring: Set<PlanCapture.Part> = []) -> PlanCapture {
        PlanCapture(text, now: Self.now, calendar: Self.calendar, ignoring: ignoring)
    }
    private func day(_ capture: PlanCapture) -> String? { capture.day.map { PlanDate.text(day: $0, Self.calendar) } }

    @Test func aLineBecomesATaskWithItsParts() {
        let capture = read("Call the harbour tomorrow 9:00 #Trip 15 min !now")
        #expect(capture.title == "Call the harbour")
        #expect(day(capture) == "2027-01-07")
        #expect(capture.values(.task, calendar: Self.calendar) == [
            "due": "2027-01-07", "remind_at": "2027-01-07T09:00", "minutes": "15", "project": "Trip", "priority": "now"
        ])
        #expect(capture.values(.idea, calendar: Self.calendar)["status"] == "idea")
    }

    @Test(arguments: [
        ("Water plants today", "2027-01-06"), ("Blumen gießen morgen", "2027-01-07"), ("Post übermorgen", "2027-01-08"),
        ("Bins on friday", "2027-01-08"), ("Bins next wednesday", "2027-01-13"), ("Müll am Montag", "2027-01-11"), ("Pay rent in 3 days", "2027-01-09"),
        ("Check in 2 weeks", "2027-01-20"), ("Dentist 5.1.", "2028-01-05"), ("Dentist 9.2.2027", "2027-02-09"), ("Tax by 31 Jan", "2027-01-31"),
        ("Tax jan 31 2028", "2028-01-31"), ("Tax 2027-03-01", "2027-03-01"), ("Plan next week", "2027-01-11")
    ])
    func daysInTwoLanguages(_ text: String, _ expected: String) {
        let capture = read(text)
        #expect(day(capture) == expected)
        #expect(!capture.title.isEmpty && capture.title.split(separator: " ").count <= 2)
    }

    @Test(arguments: [("Call at 9", "2027-01-07", 540), ("Call 18:30", "2027-01-06", 1110), ("Anrufen um 16 Uhr", "2027-01-06", 960), ("Call 3pm", "2027-01-06", 900), ("Read tonight", "2027-01-06", 1140)])
    func aTimeThatHasPassedMeansTomorrow(_ text: String, _ expected: String, _ minutes: Int) {
        let capture = read(text)
        #expect(day(capture) == expected)
        #expect(capture.time == minutes)
    }

    @Test(arguments: ["Buy 3 lamps", "Watch the sun rise", "Read chapter 12", "Fix the !important rule", "Issue #12", "May I ask", "Ratio 3.5", "Version 31.2.", "Meet at noon"])
    func wordsThatOnlyLookLikePartsStay(_ text: String) {
        let capture = read(text)
        #expect(capture.title == text)
        #expect(capture.parts.isEmpty)
    }

    @Test func aPartThatTheOwnerPutsBackStaysInTheTitle() {
        let capture = read("Song Monday 9:00", ignoring: [.day])
        #expect(capture.title == "Song Monday")
        #expect(day(capture) == "2027-01-07")
        #expect(read("Song Monday 9:00", ignoring: [.day, .time]).title == "Song Monday 9:00")
    }

    @Test func aLinkAloneIsNamedByItsHost() {
        let capture = read("https://events.example/a?b=C")
        #expect(capture.title == "events.example")
        #expect(capture.values(.task)["url"] == "https://events.example/a?b=C")
    }
}
