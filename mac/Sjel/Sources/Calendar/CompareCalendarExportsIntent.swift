import AppIntents
import Foundation
import UniformTypeIdentifiers

struct CalendarExportDestination: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Connected Calendar")
    static let defaultQuery = CalendarExportDestinationQuery()

    let id: String
    let title: String
    let account: String
    var displayRepresentation: DisplayRepresentation { .init(title: "\(title)", subtitle: "\(account)") }

    init(_ calendar: ReviewCalendar) {
        id = calendar.id
        title = calendar.title
        account = calendar.account
    }
}

struct CalendarExportDestinationQuery: EntityQuery {
    func entities(for identifiers: [CalendarExportDestination.ID]) async throws -> [CalendarExportDestination] {
        let selected = Set(identifiers)
        return try await suggestedEntities().filter { selected.contains($0.id) }
    }

    func suggestedEntities() async throws -> [CalendarExportDestination] {
        try await CalendarReviewReader.comparisonCalendars().map(CalendarExportDestination.init)
    }
}

struct CompareCalendarExportsIntent: AppIntent {
    static let title: LocalizedStringResource = "Compare Calendar Exports"
    static let description = IntentDescription("Compare local .ics files with explicitly selected Apple Calendar calendars. Returns counts only and makes no changes.")

    @Parameter(title: "Calendar Exports", supportedContentTypes: [.calendarEvent])
    var files: [IntentFile]

    @Parameter(title: "Calendars")
    var calendars: [CalendarExportDestination]

    static var parameterSummary: some ParameterSummary {
        Summary("Compare \(\.$files) against \(\.$calendars)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard !calendars.isEmpty else { throw CalendarExportError.selectCalendars }
        guard files.count <= CalendarExportFile.maxFiles else { throw CalendarExportError.batchLimit }
        let inputs = try files.map { file in
            if let url = file.fileURL { return try CalendarExportFile(url: url) }
            return try CalendarExportFile(name: file.filename, data: file.data)
        }
        let results = try await CalendarReviewReader.compareExports(inputs, calendarIDs: Set(calendars.map(\.id)))
        return .result(value: CalendarExportResult.summary(results))
    }
}
