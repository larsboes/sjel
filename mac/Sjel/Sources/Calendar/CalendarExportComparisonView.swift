import SjelKit
import SwiftUI
import UniformTypeIdentifiers

struct CalendarExportComparisonView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var calendars: [ReviewCalendar] = []
    @State private var selected: Set<String> = []
    @State private var files: [URL] = []
    @State private var results: [CalendarExportResult]?
    @State private var choosing = false
    @State private var reading = true
    @State private var comparing = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Compare Calendar Exports").font(.title2.bold())
            Text("Check the dates in local .ics files against selected Apple Calendar calendars. Choose the Google calendars you want to check. Nothing is imported or saved.")
                .foregroundStyle(SjelText.secondary)
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            HStack {
                Button("Choose .ics Files…", systemImage: "folder") { choosing = true }
                    .disabled(comparing)
                Text("\(files.count) files selected").foregroundStyle(SjelText.secondary)
                Spacer()
                if reading || comparing { ProgressView().controlSize(.small) }
            }
            if !reading && calendars.isEmpty && error == nil {
                Text("No connected calendars found. Check your accounts in Apple Calendar.")
                    .foregroundStyle(SjelText.secondary)
            }
            if !calendars.isEmpty {
                GroupBox("Calendars to compare against") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(calendars) { calendar in
                                Toggle(calendar.label, isOn: selection(for: calendar.id))
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 145)
                }.disabled(comparing)
            }
            if let results {
                Text(CalendarExportResult.summary(results)).font(.headline)
                List(Array(results.enumerated()), id: \.offset) { _, result in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(result.event.title.isEmpty ? "Untitled event" : result.event.title)
                        Text("\(result.outcome.rawValue) · \(result.explanation)")
                            .foregroundStyle(SjelText.secondary)
                        HStack {
                            Text(result.event.fileName)
                            if let schedule = result.event.schedule {
                                Text(schedule.start.formatted(date: .abbreviated, time: schedule.allDay ? .omitted : .shortened))
                            }
                        }.font(.callout).foregroundStyle(SjelText.secondary)
                        if result.event.normalizedAllDayEnd {
                            Text("Equal all-day start and end treated as one day.").font(.callout).foregroundStyle(SjelText.secondary)
                        }
                    }.padding(.vertical, 3)
                }.frame(minHeight: 125)
                Text("Not found is limited to the selected calendars’ local data near the export date. It doesn’t prove the event is missing from Google Calendar.")
                    .font(.callout).foregroundStyle(SjelText.secondary)
            } else { Spacer(minLength: 0) }
            HStack {
                Button("Done") { dismiss() }.disabled(comparing)
                Spacer()
                Button("Compare", systemImage: "calendar.badge.checkmark") { compare() }
                    .buttonStyle(.glassProminent)
                    .disabled(reading || comparing || files.isEmpty || selected.isEmpty)
            }
        }
        .padding(SjelSpacing.xl)
        .frame(minWidth: 580, minHeight: 525)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.calendarEvent], allowsMultipleSelection: true) { result in
            do {
                let chosen = try result.get()
                guard chosen.count <= CalendarExportFile.maxFiles else { throw CalendarExportError.batchLimit }
                files = chosen
                results = nil
                error = nil
            } catch { self.error = error.localizedDescription }
        }
        .task {
            defer { reading = false }
            do { calendars = try await CalendarReviewReader.comparisonCalendars(requestAccess: true) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func selection(for id: String) -> Binding<Bool> {
        Binding(get: { selected.contains(id) }, set: { checked in
            if checked { selected.insert(id) } else { selected.remove(id) }
            results = nil
            error = nil
        })
    }

    private func compare() {
        let urls = files
        let calendarIDs = selected
        results = nil
        error = nil
        comparing = true
        Task {
            defer { comparing = false }
            do {
                results = try await Task.detached(priority: .userInitiated) {
                    let inputs = try urls.map { try CalendarExportFile(url: $0) }
                    return try await CalendarReviewReader.compareExports(inputs, calendarIDs: calendarIDs)
                }.value
            } catch { self.error = error.localizedDescription }
        }
    }
}
