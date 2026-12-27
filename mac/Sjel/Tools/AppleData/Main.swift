import Contacts
import EventKit
import Foundation

@main enum AppleData {
    static let usage = """
    Sjel · the calendars and contacts of this Mac

    apple-data status
    apple-data calendar list
    apple-data calendar events [--calendar NAME_OR_ID]... [--from DATE] [--until DATE]
    apple-data calendar create [--calendar NAME_OR_ID] --title TITLE --start DATE --end DATE [--apply TOKEN]
    apple-data calendar update --id EVENT_ID [--title TITLE] [--start DATE --end DATE] [--apply TOKEN]
    apple-data calendar compare --calendar NAME_OR_ID... FILE.ics ...
    apple-data contacts find NAME

    DATE is YYYY-MM-DD (all-day, exclusive end) or a time with an offset, such as 2030-01-01T10:00:00+01:00.
    events reads all calendars for the next seven days, unless you name others. At most 90 days.
    create and update only show a preview. Check it, then run the same command with --apply and its applyToken.
    No command deletes, moves or invites, and none changes a contact.
    """

    static func main() async {
        do { try await run(Array(CommandLine.arguments.dropFirst())) } catch {
            FileHandle.standardError.write(Data(((error as? LocalizedError)?.errorDescription ?? "The command failed.").appending("\n").utf8))
            exit(1)
        }
    }

    @MainActor private static func run(_ raw: [String]) async throws {
        let rest = Array(raw.dropFirst(2))
        switch raw.prefix(2).joined(separator: " ") {
        case "", "--help", "-h", "help": print(usage)
        case "status":
            try show(["calendar": word(EKEventStore.authorizationStatus(for: .event).rawValue), "contacts": word(CNContactStore.authorizationStatus(for: .contacts).rawValue)])
        case "calendar list":
            _ = try Arguments(rest)
            let store = try await calendars(), standard = store.defaultCalendarForNewEvents?.calendarIdentifier
            try show(store.calendars(for: .event).map {
                CalendarRow(id: $0.calendarIdentifier, name: $0.title, account: $0.source?.title ?? "", canChange: $0.allowsContentModifications,
                            isDefault: $0.calendarIdentifier == standard)
            })
        case "calendar events": try await events(Arguments(rest, options: ["--calendar", "--from", "--until"], repeated: ["--calendar"]))
        case "calendar create": try await create(Arguments(rest, options: ["--calendar", "--title", "--start", "--end", "--apply"]))
        case "calendar update": try await update(Arguments(rest, options: ["--id", "--title", "--start", "--end", "--apply"]))
        case "calendar compare":
            let arguments = try Arguments(rest, options: ["--calendar"], repeated: ["--calendar"], values: CalendarExportFile.maxFiles)
            let store = try await calendars(), chosen = try selected(arguments, in: store) ?? []
            let files = try arguments.values.map { try CalendarExportFile(url: URL(filePath: $0)) }
            let results = try await CalendarReviewReader.compareExports(files, calendarIDs: Set(chosen.map(\.calendarIdentifier)))
            // No event, file name or calendar ID.
            print("Checked \(chosen.count) calendars. \(CalendarExportResult.summary(results))")
        case "contacts find": try await find(Arguments(rest, values: 1))
        default: throw AppleDataError("Unknown command. See apple-data --help.")
        }
    }

    // MARK: - Calendar

    private struct CalendarRow: Encodable { let id, name, account: String; let canChange, isDefault: Bool }

    private struct EventRow: Encodable {
        let id, calendar, title, start, end: String
        let location: String?
        let repeats: Bool
        init(_ event: EKEvent) {
            (id, calendar, title) = (event.eventIdentifier ?? "", event.calendar?.title ?? "", event.title ?? "(untitled)")
            (start, end) = (time(event).start.label(), time(event).end.label())
            location = event.location.flatMap { $0.isEmpty ? nil : $0 }
            repeats = event.hasRecurrenceRules || event.isDetached
        }
    }

    private struct Preview: Encodable {
        let calendar: String
        let before: EventRow?
        let title, start, end, applyToken: String
    }

    private static func time(_ event: EKEvent) -> (start: EventTime, end: EventTime) {
        let end = event.isAllDay ? EventTime.exclusiveEnd(ofLastDay: event.endDate, start: event.startDate) : event.endDate!
        return (EventTime(date: event.startDate, allDay: event.isAllDay), EventTime(date: end, allDay: event.isAllDay))
    }

    @MainActor private static func calendars() async throws -> EKEventStore {
        let store = EKEventStore()
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return store
        case .notDetermined, .writeOnly:
            if (try? await store.requestFullAccessToEvents()) == true { return EKEventStore() }
        default: break
        }
        throw noAccess("Calendars")
    }

    private static func noAccess(_ name: String) -> AppleDataError {
        AppleDataError("No access. The owner allows the terminal app in System Settings > Privacy & Security > \(name).")
    }

    /// Nil when the command names no calendar.
    private static func selected(_ arguments: Arguments, in store: EKEventStore) throws -> [EKCalendar]? {
        try arguments.options["--calendar"]?.map { try pick($0, from: store.calendars(for: .event), id: \.calendarIdentifier, name: \.title) }
    }

    @MainActor private static func events(_ arguments: Arguments) async throws {
        let from = try arguments["--from"].map { try EventTime($0).date } ?? .now
        let until = try arguments["--until"].map { try EventTime($0).date } ?? from.addingTimeInterval(7 * 86_400)
        guard from < until, until.timeIntervalSince(from) <= 90 * 86_400 + 3600 else { throw AppleDataError("Choose a range of up to 90 days. The end is exclusive.") }
        let store = try await calendars()
        let found = store.events(matching: store.predicateForEvents(withStart: from, end: until, calendars: try selected(arguments, in: store)))
        try show(found.filter { $0.status != .canceled }.sorted { $0.startDate < $1.startDate }.map(EventRow.init))
    }

    private static func change(_ arguments: Arguments) throws -> EventChange {
        try EventChange(title: arguments["--title"], start: arguments["--start"].map { try EventTime($0) }, end: arguments["--end"].map { try EventTime($0) })
    }

    @MainActor private static func create(_ arguments: Arguments) async throws {
        let change = try change(arguments)
        guard let title = change.title, let start = change.start, let end = change.end else { throw AppleDataError("create needs --title, --start and --end.") }
        let store = try await calendars()
        guard let calendar = try selected(arguments, in: store)?.first ?? store.defaultCalendarForNewEvents, calendar.allowsContentModifications else {
            throw AppleDataError("This calendar cannot be changed. Choose one with canChange from: apple-data calendar list")
        }
        // A second run of the same command, after an unclear end of the first one, must not add the event twice.
        let sameTime = store.events(matching: store.predicateForEvents(withStart: start.date, end: end.date, calendars: [calendar]))
        guard !sameTime.contains(where: { $0.title == title && time($0) == (start, end) }) else { throw AppleDataError("The calendar already has this event.") }
        let token = change.token(calendar: calendar.calendarIdentifier, event: nil, version: [])
        guard try isApproved(arguments, token) else {
            return try show(Preview(calendar: calendar.title, before: nil, title: title, start: start.label(), end: end.label(), applyToken: token))
        }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        try save(change, to: event, in: store)
    }

    @MainActor private static func update(_ arguments: Arguments) async throws {
        let change = try change(arguments)
        guard let id = arguments["--id"] else { throw AppleDataError("update needs --id from: apple-data calendar events") }
        let store = try await calendars()
        guard let event = store.event(withIdentifier: id), let calendar = event.calendar else { throw AppleDataError("No event has this ID.") }
        guard calendar.allowsContentModifications, event.status != .canceled, !event.hasRecurrenceRules, !event.isDetached, !event.hasAttendees,
              event.organizer?.isCurrentUser ?? true else {
            throw AppleDataError("Only a single event of the owner without guests can change here.")
        }
        let old = time(event)
        let version = [event.title ?? "", old.start.label(zone: .gmt), old.end.label(zone: .gmt), "\(event.lastModifiedDate?.timeIntervalSince1970 ?? 0)"]
        let token = change.token(calendar: calendar.calendarIdentifier, event: id, version: version)
        guard try isApproved(arguments, token) else {
            return try show(Preview(calendar: calendar.title, before: EventRow(event), title: change.title ?? event.title ?? "",
                                    start: (change.start ?? old.start).label(), end: (change.end ?? old.end).label(), applyToken: token))
        }
        try save(change, to: event, in: store)
    }

    private static func isApproved(_ arguments: Arguments, _ token: String) throws -> Bool {
        guard let given = arguments["--apply"] else { return false }
        guard given == token else { throw AppleDataError("The event or the change differs from the preview. Nothing changed. Make a new preview.") }
        return true
    }

    private static func save(_ change: EventChange, to event: EKEvent, in store: EKEventStore) throws {
        if let title = change.title { event.title = title }
        if let start = change.start, let end = change.end {
            event.isAllDay = start.allDay
            event.startDate = start.date
            event.endDate = end.allDay ? EventTime.lastDay(ofExclusiveEnd: end.date) : end.date
        }
        do { try store.save(event, span: .thisEvent, commit: true) } catch { throw AppleDataError("Calendar did not save the event. Read the events before you try again.") }
        try show(EventRow(event))
    }

    // MARK: - Contacts

    private struct ContactRow: Encodable { let name, organization: String; let phones, emails: [String]; let birthday: String? }

    @MainActor private static func find(_ arguments: Arguments) async throws {
        guard let name = arguments.values.first?.trimmingCharacters(in: .whitespaces), name.count >= 2 else {
            throw AppleDataError("Give a name of at least two letters.")
        }
        let store = CNContactStore()
        guard (try? await store.requestAccess(for: .contacts)) == true else { throw noAccess("Contacts") }
        let keys: [any CNKeyDescriptor] = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)]
            + [CNContactOrganizationNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactBirthdayKey].map { $0 as any CNKeyDescriptor }
        let found = try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys)
        guard found.count <= 10 else { throw AppleDataError("\(found.count) contacts match. Give more of the name.") }
        try show(found.map { contact in
            ContactRow(name: CNContactFormatter.string(from: contact, style: .fullName) ?? "", organization: contact.organizationName,
                       phones: contact.phoneNumbers.map(\.value.stringValue), emails: contact.emailAddresses.map { $0.value as String },
                       birthday: contact.birthday.flatMap { day in
                           guard let month = day.month, let date = day.day else { return nil }
                           return (day.year.map { String(format: "%04d-", $0) } ?? "--") + String(format: "%02d-%02d", month, date)
                       })
        })
    }

    // MARK: - Output

    /// EventKit and Contacts number their states in the same way.
    private static func word(_ status: Int) -> String {
        [0: "not asked", 1: "restricted", 2: "denied", 3: "allowed"][status] ?? "limited"
    }

    private static func show(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    }
}
