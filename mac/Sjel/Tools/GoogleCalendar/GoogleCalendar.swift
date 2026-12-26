import CryptoKit
import Foundation

struct GoogleCalendar: Sendable {
    struct CalendarInfo: Codable, Sendable {
        let id: String
        let summary: String
        let summaryOverride: String?
        let accessRole: String
        let primary: Bool?
        var name: String { summaryOverride ?? summary }
        var owned: Bool { accessRole == "owner" }
    }

    struct EventTime: Codable, Equatable, Sendable {
        let date: String?
        let dateTime: String?
        let timeZone: String?

        init(_ raw: String) throws {
            if Self.day(raw, timeZone: .gmt) != nil {
                self.init(date: raw, dateTime: nil, timeZone: nil)
            } else if Self.instant(raw) != nil {
                self.init(date: nil, dateTime: raw, timeZone: nil)
            } else {
                throw CalendarCLIError("Use a date YYYY-MM-DD or a timestamp with an offset (e.g. 2026-12-01T10:00:00+01:00).")
            }
        }

        private init(date: String?, dateTime: String?, timeZone: String?) {
            self.date = date
            self.dateTime = dateTime
            self.timeZone = timeZone
        }

        var label: String { date ?? dateTime ?? "unknown" }

        func value(in zone: TimeZone) -> Date? {
            if let date, dateTime == nil { return Self.day(date, timeZone: zone) }
            if let dateTime, date == nil { return Self.instant(dateTime) }
            return nil
        }

        private static func day(_ raw: String, timeZone: TimeZone) -> Date? {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.calendar = Calendar(identifier: .gregorian)
            format.timeZone = timeZone
            format.dateFormat = "yyyy-MM-dd"
            guard let result = format.date(from: raw), format.string(from: result) == raw else { return nil }
            return result
        }

        static func instant(_ raw: String) -> Date? {
            guard raw.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]{1,9})?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])$"#,
                            options: .regularExpression) != nil,
                  day(String(raw.prefix(10)), timeZone: .gmt) != nil else { return nil }
            let formatter = ISO8601DateFormatter()
            if raw.contains(".") { formatter.formatOptions.insert(.withFractionalSeconds) }
            return formatter.date(from: raw)
        }

        static func validate(start: EventTime, end: EventTime) throws {
            guard (start.date != nil) == (end.date != nil), let a = start.value(in: .gmt), let b = end.value(in: .gmt), b > a else {
                throw CalendarCLIError("End must be later than start and use the same date type. An all-day end is exclusive.")
            }
        }
    }

    struct Event: Decodable, Sendable {
        struct Organizer: Decodable, Sendable {
            let isSelf: Bool?
            enum CodingKeys: String, CodingKey { case isSelf = "self" }
        }
        struct Attendee: Decodable, Sendable {} // Only presence matters; no addresses returned.

        let id: String
        let etag: String?
        let summary: String?
        let iCalUID: String?
        let start: EventTime?
        let end: EventTime?
        let status: String?
        let eventType: String?
        let recurringEventId: String?
        let recurrence: [String]?
        let attendees: [Attendee]?
        let attendeesOmitted: Bool?
        let organizer: Organizer?
        let locked: Bool?

        var isSafeToEdit: Bool {
            status == "confirmed" && eventType == "default" && organizer?.isSelf == true && locked != true
                && recurringEventId == nil && (recurrence ?? []).isEmpty && (attendees ?? []).isEmpty && attendeesOmitted != true
        }

        func candidate(calendarID: String, timeZone: TimeZone) throws -> CalendarExportCandidate {
            guard let start, let end, (start.date != nil) == (end.date != nil),
                  let a = start.value(in: timeZone), let b = end.value(in: timeZone), b >= a else {
                throw CalendarCLIError("A potential Google match has an unreadable schedule. No comparison result was reported.")
            }
            return .init(calendarID: calendarID, id: id, externalID: iCalUID, title: summary ?? "", start: a, end: b, allDay: start.date != nil)
        }
    }

    struct Changes: Codable, Equatable, Sendable {
        let id: String?
        let summary: String?
        let start: EventTime?
        let end: EventTime?

        init(id: String? = nil, summary: String?, start: EventTime?, end: EventTime?) throws {
            if let summary {
                guard !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, summary.utf8.count <= 1024,
                      !summary.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    throw CalendarCLIError("Use a nonempty single-line title (up to 1 KB).")
                }
            }
            if let id {
                guard id.range(of: #"^[a-v0-9]{5,1024}$"#, options: .regularExpression) != nil else {
                    throw CalendarCLIError("Use the event ID from the create preview.")
                }
            }
            if let start, let end { try EventTime.validate(start: start, end: end) }
            else if start != nil || end != nil { throw CalendarCLIError("Supply both --start and --end when rescheduling.") }
            guard summary != nil || start != nil else { throw CalendarCLIError("Supply a title or schedule change.") }
            self.id = id
            self.summary = summary
            self.start = start
            self.end = end
        }
    }

    private struct Page<Item: Decodable>: Decodable {
        let items: [Item]?
        let nextPageToken: String?
    }

    private static let basicFields = "id,summary,start,end,status,iCalUID"
    private static let editFields = basicFields + ",etag,eventType,recurringEventId,recurrence,attendees(self),attendeesOmitted,organizer(self),locked"
    private let token: String
    private let transport: @Sendable (URLRequest) async throws -> (Data, Int)

    init(token: String, transport: @escaping @Sendable (URLRequest) async throws -> (Data, Int) = calendarHTTPS) {
        self.token = token
        self.transport = transport
    }

    func calendars() async throws -> [CalendarInfo] {
        try await pages(path: ["users", "me", "calendarList"], query: [
            "fields": "nextPageToken,items(id,summary,summaryOverride,accessRole,primary)", "maxResults": "250",
        ])
    }

    static func select(_ selectors: [String], from calendars: [CalendarInfo]) throws -> [CalendarInfo] {
        var seen = Set<String>()
        return try (selectors.isEmpty ? ["primary"] : selectors).compactMap { selector in
            let matches = selector == "primary" ? calendars.filter { $0.primary == true } : calendars.filter { $0.id == selector }
            let named = matches.isEmpty && selector != "primary" ? calendars.filter { $0.name == selector } : matches
            guard named.count == 1, let calendar = named.first else {
                throw CalendarCLIError("Calendar unavailable or name ambiguous. Get the exact ID from calendars.")
            }
            guard ["reader", "writer", "owner"].contains(calendar.accessRole) else {
                throw CalendarCLIError("Google allows only free/busy access to a selected calendar.")
            }
            return seen.insert(calendar.id).inserted ? calendar : nil
        }
    }

    func events(in calendarID: String, from: Date, until: Date) async throws -> [Event] {
        let format = ISO8601DateFormatter()
        return try await pages(path: ["calendars", calendarID, "events"], query: [
            "timeMin": format.string(from: from), "timeMax": format.string(from: until), "singleEvents": "true",
            "showDeleted": "false", "maxResults": "250", "fields": "nextPageToken,items(\(Self.basicFields))",
        ])
    }

    func compare(_ exports: [CalendarExportEvent], calendars: [CalendarInfo], zone: TimeZone = .current) async throws -> [CalendarExportResult] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let supported = exports.filter { $0.schedule != nil }
        let titles = Set(supported.map { CalendarReview.normalize($0.title) }.filter { !$0.isEmpty })
        let uids = Set(supported.compactMap(\.uid))
        let windows = CalendarExportComparison.queryDays(for: supported, calendar: calendar)
        guard windows.count * calendars.count <= 200 else {
            throw CalendarCLIError("Too many date windows across the selected calendars. Compare a smaller batch.")
        }
        var candidates = Set<CalendarExportCandidate>()
        for source in calendars {
            for window in windows {
                let events = try await events(in: source.id, from: window.lowerBound, until: window.upperBound)
                for event in events where event.status != "cancelled" {
                    if event.iCalUID.map(uids.contains) == true || event.summary.map({ titles.contains(CalendarReview.normalize($0)) }) == true {
                        candidates.insert(try event.candidate(calendarID: source.id, timeZone: zone))
                    }
                }
            }
        }
        return CalendarExportComparison.compare(exports, with: Array(candidates), calendar: calendar)
    }

    func editableEvent(calendar: CalendarInfo, id: String) async throws -> Event {
        try requireOwner(calendar)
        let event: Event = try await request(["calendars", calendar.id, "events", id], query: ["fields": Self.editFields])
        guard event.isSafeToEdit, event.etag != nil else {
            throw CalendarCLIError("Only confirmed, non-recurring events you organize with no guests can be edited.")
        }
        return event
    }

    func create(calendar: CalendarInfo, changes: Changes) async throws -> Event {
        try requireOwner(calendar)
        guard changes.id != nil, changes.summary != nil, changes.start != nil, changes.end != nil else {
            throw CalendarCLIError("Create requires a preview ID, title, start and end.")
        }
        return try await request(["calendars", calendar.id, "events"], method: "POST",
                                 query: ["fields": Self.basicFields, "sendUpdates": "none"], body: try JSONEncoder().encode(changes))
    }

    func edit(calendar: CalendarInfo, before: Event, previewVersion: String, changes: Changes) async throws -> Event {
        try requireOwner(calendar)
        guard before.isSafeToEdit, let etag = before.etag, etag == previewVersion, changes.id == nil else {
            throw CalendarCLIError("The event changed or is not editable. Review a fresh preview before applying.")
        }
        return try await request(["calendars", calendar.id, "events", before.id], method: "PATCH",
                                 query: ["fields": Self.basicFields, "sendUpdates": "none"], body: try JSONEncoder().encode(changes), etag: etag)
    }

    static func fingerprint(calendar: String, event: String, etag: String?, changes: Changes) throws -> String {
        struct Payload: Encodable {
            let calendar: String
            let event: String
            let etag: String?
            let changes: Changes
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(Payload(calendar: calendar, event: event, etag: etag, changes: changes))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func requireOwner(_ calendar: CalendarInfo) throws {
        guard calendar.owned else { throw CalendarCLIError("Writes are limited to calendars you own.") }
    }

    private func pages<Item: Decodable>(path: [String], query: [String: String]) async throws -> [Item] {
        var result = [Item]()
        var params = query
        for _ in 0..<20 {
            let page: Page<Item> = try await request(path, query: params)
            result += page.items ?? []
            guard let token = page.nextPageToken else { return result }
            params["pageToken"] = token
        }
        throw CalendarCLIError("Google returned too many results. Narrow the date range and try again.")
    }

    private func request<Result: Decodable>(_ path: [String], method: String = "GET", query: [String: String],
                                              body: Data? = nil, etag: String? = nil) async throws -> Result {
        var url = URLComponents(string: "https://www.googleapis.com")!
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw CalendarCLIError("Invalid calendar or event ID.") }
        url.percentEncodedPath = "/calendar/v3/" + path.map { $0.addingPercentEncoding(withAllowedCharacters: safe)! }.joined(separator: "/")
        url.queryItems = query.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: url.url!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-Match") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, status) = try await transport(request)
        switch status {
        case 200...299:
            guard let value = try? JSONDecoder().decode(Result.self, from: data) else {
                throw CalendarCLIError("Google returned an unreadable Calendar response. For a write, check the event before retrying.")
            }
            return value
        case 401: throw CalendarCLIError("Google Calendar authorization expired or was revoked.")
        case 403: throw CalendarCLIError("Google denied the Calendar request. Check whether Calendar API is enabled and the account has access.")
        case 404: throw CalendarCLIError("Calendar or event not found or no longer accessible.")
        case 409: throw CalendarCLIError("Event ID already exists. Check the calendar instead of retrying with another ID.")
        case 412: throw CalendarCLIError("The event changed after preview. No edit applied.")
        default: throw CalendarCLIError("Google Calendar request failed (HTTP \(status)). For a write, check before retrying.")
        }
    }
}
