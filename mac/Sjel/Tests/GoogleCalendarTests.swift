import Foundation

@main enum GoogleCalendarTests {
    typealias API = GoogleCalendar

    static func main() async throws {
        try callback()
        try await loopback()
        try await api()
        print("Passed Google Calendar tests: callback state, scoped reads, local matching, pagination, owner-only writes, preview binding and stale edits. No Google account used.")
    }

    private static func callback() throws {
        let code = CalendarLoopback.callback("GET /?state=test-state&code=local%2Bfixture HTTP/1.1\r\n", state: "test-state")
        precondition(code?.code == "local+fixture" && code?.denied == false)
        precondition(CalendarLoopback.callback("GET /?state=bad&code=fixture HTTP/1.1", state: "test-state") == nil)
        precondition(CalendarLoopback.callback("GET /?state=test-state&state=other&code=fixture HTTP/1.1", state: "test-state") == nil)
        precondition(CalendarLoopback.callback("GET /?state=test-state&code=two&code=codes HTTP/1.1", state: "test-state") == nil)
        precondition(CalendarLoopback.callback("GET /?state=test-state&error=access_denied HTTP/1.1", state: "test-state")?.denied == true)
        precondition(CalendarLoopback.callback("POST /?state=test-state&code=fixture HTTP/1.1", state: "test-state") == nil)
        precondition(CalendarOAuth.scopes.count == 3 && !CalendarOAuth.scopes.contains("https://www.googleapis.com/auth/calendar.events"))
        precondition(CalendarOAuth.isClientID("123-fixture.apps.googleusercontent.com"))
        precondition(!CalendarOAuth.isClientID("YOUR_CLIENT_ID.apps.googleusercontent.com"))
        precondition(!CalendarOAuth.isClientID("1234567890"))
    }

    private static func loopback() async throws {
        let listener = try CalendarLoopback()
        let callback = URL(string: "http://127.0.0.1:\(listener.port)/?state=fixture-state&code=fixture-code")!
        let read = Task.detached { try listener.authorizationCode(state: "fixture-state") }
        let (data, status) = try await calendarHTTPS(URLRequest(url: callback))
        let code = try await read.value
        precondition(status == 200 && code == "fixture-code" && !String(decoding: data, as: UTF8.self).contains(code))
    }

    private static func api() async throws {
        let stub = Stub()
        let api = API(token: "fixture", transport: { request in await stub.reply(request) })
        let calendars = try await api.calendars()
        precondition(calendars.count == 2)
        let owned = try API.select([], from: calendars)[0]
        let shared = try API.select(["Example Shared"], from: calendars)[0]
        precondition(owned.owned && !shared.owned)
        try reject { _ = try API.select(["missing"], from: calendars) }
        try reject { _ = try API.EventTime("2026-02-30") }
        try reject { _ = try API.EventTime("2026-12-01T10:00:00") }
        let start = try API.EventTime("2026-12-01"), end = try API.EventTime("2026-12-02")
        let timed = try API.EventTime("2026-12-01T10:00:00+01:00")
        try reject { try API.EventTime.validate(start: start, end: start) }
        try reject { try API.EventTime.validate(start: start, end: timed) }

        let export = try CalendarExportFile(name: "sample.ics", data: Data("""
        BEGIN:VCALENDAR
        BEGIN:VEVENT
        SUMMARY:Export only title
        UID:local-only-fixture
        DTSTART;VALUE=DATE:20261201
        DTEND;VALUE=DATE:20261201
        END:VEVENT
        END:VCALENDAR
        """.utf8))
        let zone = TimeZone(identifier: "Europe/Berlin")!
        let exports = try ICalendarExport.events(in: [export], timeZone: zone)
        let results = try await api.compare(exports, calendars: [owned], zone: zone)
        precondition(results.map(\.outcome) == [.matched] && exports[0].normalizedAllDayEnd)
        let reads = await stub.requests
        precondition(reads.count == 4 && reads.allSatisfy { $0.httpMethod == "GET" })
        precondition(reads.allSatisfy { request in
            request.url!.host == "www.googleapis.com" && request.httpBody == nil
                && !request.url!.absoluteString.contains("local-only-fixture")
                && !request.url!.absoluteString.contains("Export")
        })
        precondition(URLComponents(url: reads[2].url!, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "timeMin" }) == true)

        let creation = try API.Changes(id: "sample123", summary: "New fixture", start: start, end: end)
        do { _ = try await api.create(calendar: shared, changes: creation); preconditionFailure("Shared write accepted") }
        catch is CalendarCLIError {}
        let unchanged = await stub.requests.count
        precondition(unchanged == reads.count)
        _ = try await api.create(calendar: owned, changes: creation)
        let before = try await api.editableEvent(calendar: owned, id: "sample123")
        let edit = try API.Changes(summary: "Renamed fixture", start: nil, end: nil)
        let stamp = try API.fingerprint(calendar: owned.id, event: before.id, etag: before.etag, changes: edit)
        let different = try API.fingerprint(calendar: owned.id, event: before.id, etag: "old", changes: edit)
        precondition(stamp != different)
        do { _ = try await api.edit(calendar: owned, before: before, previewVersion: "old", changes: edit); preconditionFailure("Stale version accepted") }
        catch is CalendarCLIError {}
        _ = try await api.edit(calendar: owned, before: before, previewVersion: "\"v1\"", changes: edit)
        let requests = await stub.requests
        let writes = requests.filter { $0.httpMethod != "GET" }
        precondition(writes.map(\.httpMethod) == ["POST", "PATCH"])
        let new = try JSONDecoder().decode(API.Changes.self, from: writes[0].httpBody!)
        precondition(new.id == "sample123" && new.start?.date == "2026-12-01")
        precondition(writes[1].value(forHTTPHeaderField: "If-Match") == "\"v1\"")
        precondition(writes.allSatisfy { $0.url!.absoluteString.contains("sendUpdates=none") })
        let patch = try JSONSerialization.jsonObject(with: writes[1].httpBody!) as? [String: String]
        precondition(patch == ["summary": "Renamed fixture"])
        do { _ = try await api.editableEvent(calendar: owned, id: "with-guests"); preconditionFailure("Guest edit accepted") }
        catch is CalendarCLIError {}
    }

    private static func reject(_ body: () throws -> Void) throws {
        do { try body(); preconditionFailure("Invalid input accepted") }
        catch is CalendarCLIError {}
    }

    private actor Stub {
        var requests: [URLRequest] = []
        func reply(_ request: URLRequest) -> (Data, Int) {
            requests.append(request)
            let url = request.url!
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems ?? []
            let paged = query.contains { $0.name == "pageToken" }
            let event = #"{"id":"sample123","etag":"\"v1\"","summary":"Different remote title","iCalUID":"local-only-fixture","start":{"date":"2026-12-01"},"end":{"date":"2026-12-02"},"status":"confirmed","eventType":"default","organizer":{"self":true}}"#
            let json: String
            if url.path.hasSuffix("/calendarList") {
                json = paged ? #"{"items":[{"id":"shared","summary":"Example Shared","accessRole":"writer"}]}"#
                    : #"{"items":[{"id":"owned","summary":"Example Owned","accessRole":"owner","primary":true}],"nextPageToken":"more"}"#
            } else if url.path.hasSuffix("/with-guests") {
                json = String(event.dropLast()) + #", "attendees":[{"self":false}]}"#
            } else if url.path.hasSuffix("/sample123") || request.httpMethod == "POST" {
                json = event
            } else {
                precondition(url.path.hasSuffix("/owned/events"))
                json = paged ? #"{"items":[]}"# : "{\"items\":[\(event)],\"nextPageToken\":\"more\"}"
            }
            return (Data(json.utf8), 200)
        }
    }
}
