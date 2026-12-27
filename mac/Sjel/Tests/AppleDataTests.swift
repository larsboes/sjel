import Foundation

@main enum AppleDataTests {
    static func main() throws {
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = berlin

        // Dates come back as they were given, also on the day when the clock changes.
        for raw in ["2030-03-31", "2030-01-01T10:00:00+01:00"] { precondition(try! EventTime(raw, zone: berlin).label(zone: berlin) == raw) }
        for raw in ["2030-02-30", "2030-1-1", "2030-01-01T10:00:00", "tomorrow", ""] { precondition(fails { _ = try EventTime(raw, zone: berlin) }, raw) }

        // The last day of EventKit and the exclusive end of the command are the same day.
        let start = try EventTime("2030-03-30", zone: berlin), end = try EventTime("2030-04-01", zone: berlin)
        let last = EventTime.lastDay(ofExclusiveEnd: end.date, calendar: calendar)
        precondition(EventTime(date: last, allDay: true).label(zone: berlin) == "2030-03-31")
        for stored in [last.addingTimeInterval(12 * 3600), end.date.addingTimeInterval(-1), end.date] {
            precondition(EventTime.exclusiveEnd(ofLastDay: stored, start: start.date, calendar: calendar) == end.date)
        }
        precondition(EventTime.exclusiveEnd(ofLastDay: start.date, start: start.date, calendar: calendar) == last)

        // A change needs both times, of one kind and in order.
        let time = try EventTime("2030-04-02T10:00:00+02:00")
        precondition(fails { _ = try EventChange(title: nil, start: nil, end: nil) })
        precondition(fails { _ = try EventChange(title: "A", start: start, end: nil) })
        precondition(fails { _ = try EventChange(title: "A", start: start, end: time) })
        precondition(fails { _ = try EventChange(title: "A", start: end, end: start) })
        precondition(fails { _ = try EventChange(title: "A\nB", start: nil, end: nil) })

        // The token belongs to one change of one version in one calendar.
        let change = try EventChange(title: "A", start: start, end: end), other = try EventChange(title: "B", start: start, end: end)
        let tokens = [change.token(calendar: "one", event: "x", version: ["1"]), change.token(calendar: "two", event: "x", version: ["1"]),
                      change.token(calendar: "one", event: "y", version: ["1"]), change.token(calendar: "one", event: "x", version: ["2"]),
                      other.token(calendar: "one", event: "x", version: ["1"])]
        precondition(Set(tokens).count == tokens.count && tokens[0] == change.token(calendar: "one", event: "x", version: ["1"]))

        // An option that the command does not know, or that comes twice, never passes in silence.
        let arguments = try Arguments(["--calendar", "a", "--calendar", "b", "file"], options: ["--calendar"], repeated: ["--calendar"], values: 1)
        precondition(arguments.options["--calendar"] == ["a", "b"] && arguments.values == ["file"])
        for raw in [["--delete"], ["--title"], ["--title", "--start"], ["--title", "a", "--title", "b"], ["file"]] {
            precondition(fails { _ = try Arguments(raw, options: ["--title", "--start"]) })
        }

        // Two calendars can have one name. Only the ID chooses then.
        let calendars = [(id: "1", name: "Home"), (id: "2", name: "Home"), (id: "3", name: "Work")]
        precondition(try! pick("Work", from: calendars, id: \.id, name: \.name).id == "3")
        precondition(try! pick("2", from: calendars, id: \.id, name: \.name).id == "2")
        precondition(fails { _ = try pick("Home", from: calendars, id: \.id, name: \.name) })
        print("Passed the apple-data tests: dates, all-day ends, previews, options and calendar names. No real calendar or contact was read.")
    }

    private static func fails(_ work: () throws -> Void) -> Bool {
        do { try work(); return false } catch { return true }
    }
}
