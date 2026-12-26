import Foundation

@main enum GoogleCalendarCLI {
    static let usage = """
    Sjel · Google Calendar (direct API)

    google-calendar configure CLIENT_ID
    google-calendar connect [--with-client-secret] [CLIENT_ID]
    google-calendar status | disconnect
    google-calendar calendars
    google-calendar events [--calendar NAME_OR_ID] [--from DATE] [--until DATE]
    google-calendar compare [--calendar NAME_OR_ID ... | --all-readable] FILE.ics ...
    google-calendar create [--calendar NAME_OR_ID] --title TITLE --start DATE --end DATE [--apply PREVIEW]
    google-calendar update [--calendar NAME_OR_ID] --id EVENT_ID [--title TITLE] [--start DATE --end DATE] [--apply PREVIEW]

    Dates accept YYYY-MM-DD (all-day, exclusive end) or RFC3339 timestamps with an offset.
    Defaults: the primary calendar; for events, now through the next seven days.
    Create/update without --apply only previews. Review it before applying the same command
    with its preview token. Writes target only owned calendars; no deletes or guest changes.
    """

    static func main() async {
        do { try await run(Array(CommandLine.arguments.dropFirst())) }
        catch {
            let message = (error as? CalendarCLIError)?.message ?? (error as? CalendarExportError)?.errorDescription
                ?? "Calendar command failed. No raw response or credential data logged."
            FileHandle.standardError.write(Data((message + "\n").utf8))
            exit(1)
        }
    }

    @MainActor private static func run(_ args: [String]) async throws {
        guard let command = args.first, !["--help", "help", "-h"].contains(command) else { print(usage); return }
        let args = Array(args.dropFirst())
        switch command {
        case "configure":
            let (_, values) = try parse(args, maxItems: 1)
            guard let client = values.first else { throw CalendarCLIError("Use configure CLIENT_ID, not the client secret.") }
            try CalendarOAuth.configure(clientID: client)
            print("Client ID saved in Keychain. No account authorized yet by this command.")
        case "connect":
            let (options, values) = try parse(args, switches: ["--with-client-secret"], maxItems: 1)
            try await CalendarOAuth.connect(clientID: values.first, promptForSecret: options["--with-client-secret"] != nil)
            print("Connected. Authorization stored in Keychain. Run calendars to check access.")
        case "status":
            _ = try parse(args)
            if try CalendarOAuth.connected() { print("Connected (Keychain entry present).") }
            else if try CalendarOAuth.configuredClientID() != nil { print("Client ID configured. Not connected.") }
            else { print("Not connected.") }
        case "disconnect":
            _ = try parse(args)
            try await CalendarOAuth.disconnect()
            print("Disconnected. No Calendar events changed.")
        case "calendars":
            _ = try parse(args)
            let api = GoogleCalendar(token: try await CalendarOAuth.accessToken())
            try output(try await api.calendars())
        case "events":
            let (options, _) = try parse(args, flags: ["--calendar", "--from", "--until"])
            let from = try options["--from"]?.first.map { try date($0) } ?? Date.now
            let until = try options["--until"]?.first.map { try date($0) } ?? from.addingTimeInterval(7 * 86_400)
            guard from < until, until.timeIntervalSince(from) <= 90 * 86_400 else {
                throw CalendarCLIError("Choose a nonempty date range up to 90 days inclusive of the start, exclusive of the end.")
            }
            let api = GoogleCalendar(token: try await CalendarOAuth.accessToken())
            let info = try await selection(options, api: api)[0]
            let events = try await api.events(in: info.id, from: from, until: until)
            try output(events.filter { $0.status != "cancelled" }.map(EventOutput.init))
        case "compare":
            let (options, values) = try parse(args, flags: ["--calendar"], repeated: ["--calendar"],
                                             switches: ["--all-readable"], maxItems: CalendarExportFile.maxFiles)
            guard !values.isEmpty else { throw CalendarExportError.noEvents }
            let files = try values.map { try CalendarExportFile(url: URL(fileURLWithPath: $0)) }
            let zone = TimeZone.current
            let exports = try ICalendarExport.events(in: files, timeZone: zone)
            let api = GoogleCalendar(token: try await CalendarOAuth.accessToken())
            let calendars = try await selection(options, api: api)
            let results = try await api.compare(exports, calendars: calendars, zone: zone)
            // Outputs no event records, raw file names, dates or calendar IDs.
            print("Checked \(calendars.count) Google calendars. \(CalendarExportResult.summary(results))")
        case "create", "update":
            try await writeEvent(args, create: command == "create")
        default: throw CalendarCLIError("Unknown command. Run google-calendar --help.")
        }
    }

    private struct EventOutput: Encodable {
        let id: String
        let title: String
        let start: String?
        let end: String?
        init(_ event: GoogleCalendar.Event) {
            id = event.id
            title = event.summary ?? "(untitled)"
            start = event.start?.label
            end = event.end?.label
        }
    }

    private struct Preview: Encodable {
        let calendar: String
        let calendarID: String
        let eventID: String
        let titleBefore: String?
        let startBefore: String?
        let endBefore: String?
        let titleAfter: String?
        let startAfter: String?
        let endAfter: String?
        let applyToken: String
    }

    private static func writeEvent(_ args: [String], create: Bool) async throws {
        typealias API = GoogleCalendar
        var flags: Set<String> = ["--calendar", "--title", "--start", "--end", "--apply"]
        if !create { flags.insert("--id") }
        let (opts, _) = try parse(args, flags: flags)
        let apply = opts["--apply"]?.first
        let title = opts["--title"]?.first
        let start = try opts["--start"]?.first.map(API.EventTime.init)
        let end = try opts["--end"]?.first.map(API.EventTime.init)
        let id: String
        if create {
            guard title != nil, start != nil, end != nil else { throw CalendarCLIError("Create requires --title, --start and --end.") }
            if let apply {
                guard let dot = apply.firstIndex(of: ".") else { throw CalendarCLIError("Use the token from the create preview.") }
                id = String(apply[..<dot])
            } else { id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") }
        } else {
            guard let requested = opts["--id"]?.first else { throw CalendarCLIError("Specify --id from the events list.") }
            id = requested
        }
        let change = try API.Changes(id: create ? id : nil, summary: title, start: start, end: end)
        let api = API(token: try await CalendarOAuth.accessToken())
        let target = try await selection(opts, api: api)[0]
        try api.requireOwner(target)
        let before = create ? nil : try await api.editableEvent(calendar: target, id: id)
        let hash = try API.fingerprint(calendar: target.id, event: id, etag: before?.etag, changes: change)
        let expected = create ? "\(id).\(hash)" : hash
        if let apply {
            guard apply == expected else { throw CalendarCLIError("The target, changes or event version differ from the preview. No write applied.") }
            let result: API.Event
            if let before, let etag = before.etag {
                result = try await api.edit(calendar: target, before: before, previewVersion: etag, changes: change)
            } else { result = try await api.create(calendar: target, changes: change) }
            try output(EventOutput(result))
        } else {
            try output(Preview(calendar: target.name, calendarID: target.id, eventID: id,
                               titleBefore: before?.summary, startBefore: before?.start?.label, endBefore: before?.end?.label,
                               titleAfter: title ?? before?.summary, startAfter: start?.label ?? before?.start?.label,
                               endAfter: end?.label ?? before?.end?.label, applyToken: expected))
        }
    }

    private static func selection(_ options: [String: [String]], api: GoogleCalendar) async throws -> [GoogleCalendar.CalendarInfo] {
        let all = options["--all-readable"] != nil
        let selectors = options["--calendar"] ?? []
        guard !all || selectors.isEmpty else { throw CalendarCLIError("Choose --all-readable or --calendar, not both.") }
        let calendars = try await api.calendars()
        let selected = all ? calendars.filter { ["reader", "writer", "owner"].contains($0.accessRole) }
            : try GoogleCalendar.select(selectors, from: calendars)
        guard !selected.isEmpty else { throw CalendarCLIError("No readable calendars selected.") }
        return selected
    }

    private static func date(_ value: String) throws -> Date {
        guard let date = try GoogleCalendar.EventTime(value).value(in: .current) else {
            throw CalendarCLIError("Couldn't interpret the requested date in the Mac's time zone.")
        }
        return date
    }

    private static func output(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    private static func parse(_ args: [String], flags: Set<String> = [], repeated: Set<String> = [], switches: Set<String> = [],
                              maxItems: Int = 0) throws -> ([String: [String]], [String]) {
        var options: [String: [String]] = [:]
        var items: [String] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            if flags.contains(arg) {
                guard i + 1 < args.count, !args[i + 1].hasPrefix("--"), options[arg] == nil || repeated.contains(arg) else {
                    throw CalendarCLIError("Missing or duplicate option value. See --help.")
                }
                options[arg, default: []].append(args[i + 1]); i += 1
            } else if switches.contains(arg), options[arg] == nil { options[arg] = [] }
            else if !arg.hasPrefix("-"), items.count < maxItems { items.append(arg) }
            else { throw CalendarCLIError("Unexpected argument or too many files. See --help.") }
            i += 1
        }
        return (options, items)
    }
}
