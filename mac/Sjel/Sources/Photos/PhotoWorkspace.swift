import PhotoReviewKit
import Photos
import SjelKit
import SwiftUI

struct PhotoWorkspace: View {
    private enum Mode: String { case library, folder, trip }
    private struct ReferenceExtractRequest: Identifiable {
        let id = UUID()
        let shot: Shot
        let markDiscard: () -> Void
    }

    @AppStorage("smiverk.photos.workspace") private var mode = Mode.library
    @State private var extractRequest: ReferenceExtractRequest?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Photo workspace", selection: $mode) {
                    Text("Library Review").tag(Mode.library)
                    Text("Review Folder").tag(Mode.folder)
                    Text("Trip Journal").tag(Mode.trip)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 390)
                Spacer()
            }.padding(.horizontal, SjelSpacing.l).padding(.vertical, 10)
            Divider()
            ZStack {
                ReviewWindow(
                    sessionURL: SjelPaths.photoReviewState.appending(path: "session.json"),
                    defaultSize: .full,
                    offersAlbumReview: true,
                    onExtractReference: { shot, markDiscard in
                        extractRequest = ReferenceExtractRequest(shot: shot, markDiscard: markDiscard)
                    }
                ) { AlbumHandoff(selection: $0) }
                    .opacity(mode == .library ? 1 : 0)
                    .allowsHitTesting(mode == .library)
                if mode == .folder {
                    FolderReviewView()
                } else if mode == .trip {
                    TripJournalWorkspace(vault: SjelPaths.vault)
                }
            }
        }
        .sheet(item: $extractRequest) { request in
            ReferenceNoteExtractSheet(shot: request.shot, onMarkDiscard: request.markDiscard) { _ in
                extractRequest = nil
            }
        }
    }
}

private struct TripJournalWorkspace: View {
    private static var savedPlans: [URL: [TripVaultNote]] = [:]
    private enum Sheet: String, Identifiable {
        case sources, shortlist
        var id: Self { self }
    }

    let vault: URL
    @AppStorage("smiverk.photos.lastTrip") private var lastTrip = ""
    @State private var plans: [TripVaultNote]
    @State private var loading: Bool

    init(vault: URL) {
        self.vault = vault
        let cached = Self.savedPlans[vault] ?? []
        _plans = State(initialValue: cached)
        _loading = State(initialValue: cached.isEmpty)
    }
    @State private var trip: TripVaultNote?
    @State private var draft = TripPhotoDraft()
    @State private var error: String?
    @State private var search = ""
    @State private var sheet: Sheet?

    private var source: ReviewSource { ReviewSource(dates: draft.dates, albumIDs: draft.albumIDs) }
    private var hasSources: Bool { draft.dates != nil || !draft.albumIDs.isEmpty }

    var body: some View {
        Group {
            if let trip { workspace(for: trip) }
            else { tripPicker }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await reload(resume: true) }
        .sheet(item: $sheet) { sheet in
            if let trip {
                switch sheet {
                case .sources:
                    TripSourcesPicker(trip: trip, draft: draft) { dates, albums in
                        var updated = draft
                        updated.dates = dates
                        updated.albumIDs = albums
                        try save(updated, for: trip)
                    }
                case .shortlist:
                    TripJournalHandoff(trip: trip, vault: vault, picks: draft.picks) { id in
                        var updated = draft
                        updated.picks.removeAll { $0.id == id }
                        try save(updated, for: trip)
                    }
                }
            }
        }
    }

    private var tripPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Trip Journal").font(.largeTitle.bold())
            Text("Choose an Obsidian trip plan. Then compare and pick photos for a separate journal.")
                .foregroundStyle(SjelText.secondary)
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if loading {
                ProgressView("Finding trip plans…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if plans.isEmpty {
                ContentUnavailableView("No trip plans found", systemImage: "map", description: Text(
                    "Add a note with type: event and kind: trip under \(TripVaultNotes.plansPath), then refresh."
                ))
                Button("Refresh Trip Plans") { Task { await reload() } }
            } else {
                HStack {
                    SjelFilterField(prompt: "Search trip plans", text: $search, maxWidth: 320)
                    Spacer(minLength: 0)
                    Button("Refresh Trip Plans", systemImage: "arrow.clockwise") { Task { await reload() } }
                        .labelStyle(.iconOnly)
                        .help("Refresh trip plans")
                }
                let matching = plans.filter { search.isEmpty || $0.title.localizedStandardContains(search) }
                if matching.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(matching) { plan in
                                Button { choose(plan) } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "map").font(.title3).foregroundStyle(Color.accentColor)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(plan.title).font(.headline)
                                            Text(plan.dates.map { tripDateLabel($0, zone: plan.timeZone) } ?? "No dates in plan")
                                                .font(.callout).foregroundStyle(SjelText.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").foregroundStyle(SjelText.secondary)
                                    }.padding(SjelSpacing.m).contentShape(Rectangle())
                                }.buttonStyle(.plain).background(.quaternary.opacity(0.4), in: .rect(cornerRadius: SjelRadius.inset, style: .continuous))
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }.padding(22).frame(maxWidth: 720, maxHeight: .infinity, alignment: .topLeading)
    }

    private func workspace(for trip: TripVaultNote) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Button("All Trips", systemImage: "chevron.left") { self.trip = nil; lastTrip = ""; error = nil }
                    .buttonStyle(.sjelLink)
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(trip.title).font(.title.bold())
                        Text(sourceLabel(zone: trip.timeZone)).font(.callout).foregroundStyle(SjelText.secondary)
                    }
                    Spacer()
                    Button("Photo Sources…", systemImage: "calendar") { sheet = .sources }
                    Button("Shortlist (\(draft.picks.count))…", systemImage: "book.closed") { sheet = .shortlist }
                        .buttonStyle(.borderedProminent).disabled(draft.picks.isEmpty)
                }
                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled) }
            }.padding(SjelSpacing.l)
            Divider()
            if hasSources {
                let file = TripPhotoDraftStore(vault: vault, trip: trip).reviewFile(for: draft)
                ReviewWindow(sessionURL: file, journal: JournalReview(source: source, includes: { id in
                    draft.picks.contains { $0.id == id }
                }, toggle: { shot in
                    var updated = draft
                    updated.toggle(.init(id: shot.id, label: shot.captureLabel))
                    do { try save(updated, for: trip) }
                    catch { self.error = "Couldn’t save the shortlist: \(error.localizedDescription)" }
                })) { _ in EmptyView() }
                .id(file)
            } else {
                ContentUnavailableView {
                    Label("Choose photo sources", systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text("Use a date range, one or more Photos albums, or both.")
                } actions: {
                    Button("Choose Photo Sources…") { sheet = .sources }.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func sourceLabel(zone: TimeZone) -> String {
        var labels = draft.dates.map { [tripDateLabel($0, zone: zone)] } ?? []
        if !draft.albumIDs.isEmpty { labels.append(draft.albumIDs.count == 1 ? "1 album" : "\(draft.albumIDs.count) albums") }
        return labels.isEmpty ? "No photo sources selected" : labels.joined(separator: " + ")
    }

    private func choose(_ plan: TripVaultNote) {
        do {
            draft = try TripPhotoDraftStore(vault: vault, trip: plan).load() ?? TripPhotoDraft(dates: plan.dates)
            lastTrip = plan.id
            trip = plan
            error = nil
        } catch {
            self.error = "Couldn’t read the draft for \(plan.title). It was not overwritten. \(error.localizedDescription)"
        }
    }

    private func reload(resume: Bool = false) async {
        if plans.isEmpty { loading = true }
        error = nil
        let root = vault
        defer { loading = false }
        do {
            let result = try await Task.detached { try TripVaultNotes.plans(in: root) }.value
            guard !Task.isCancelled else { return }
            plans = result
            Self.savedPlans[root] = result
            if resume, trip == nil, let plan = plans.first(where: { $0.id == lastTrip }) { choose(plan) }
        } catch {
            self.error = "Couldn’t read trip plans: \(error.localizedDescription)"
        }
    }

    private func save(_ updated: TripPhotoDraft, for trip: TripVaultNote) throws {
        try TripPhotoDraftStore(vault: vault, trip: trip).save(updated)
        draft = updated
        error = nil
    }
}

private struct TripSourcesPicker: View {
    let trip: TripVaultNote
    let apply: (DateInterval?, [String]) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var includeDates: Bool
    @State private var start: Date
    @State private var end: Date
    @State private var selected: Set<String>
    @State private var albums: [ReviewAlbum] = []
    @State private var search = ""
    @State private var message: String?
    @State private var error: String?
    @State private var loading = true

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = trip.timeZone
        return calendar
    }

    init(trip: TripVaultNote, draft: TripPhotoDraft, apply: @escaping (DateInterval?, [String]) throws -> Void) {
        self.trip = trip
        self.apply = apply
        _includeDates = State(initialValue: draft.dates != nil)
        let defaults = draft.dates ?? trip.dates
        _start = State(initialValue: defaults?.start ?? .now)
        _end = State(initialValue: defaults?.end.addingTimeInterval(-1) ?? .now)
        _selected = State(initialValue: Set(draft.albumIDs))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Photo Sources").font(.title2.bold())
            Text("Dates and albums are combined. A photo appears only once, and changing sources keeps your shortlist.")
                .foregroundStyle(SjelText.secondary)
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Include photos by capture date", isOn: $includeDates).toggleStyle(.checkbox)
                    HStack {
                        DatePicker("From", selection: $start, displayedComponents: .date)
                        DatePicker("Through", selection: $end, displayedComponents: .date)
                        if let dates = trip.dates {
                            Button("Use Trip Dates") { start = dates.start; end = dates.end.addingTimeInterval(-1) }
                        }
                    }.disabled(!includeDates).environment(\.timeZone, trip.timeZone).environment(\.calendar, calendar)
                    Text("Dates use \(trip.timeZone.identifier).").font(.callout).foregroundStyle(SjelText.secondary)
                }.padding(SjelSpacing.xs).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Text("Photos albums").font(.headline)
                Spacer()
                Text("\(selected.count) selected").foregroundStyle(SjelText.secondary)
            }
            if loading { Spacer(); ProgressView("Looking for albums…"); Spacer() }
            else {
                if let message { Text(message).font(.callout).foregroundStyle(SjelText.secondary) }
                if !albums.isEmpty {
                    SjelFilterField(prompt: "Search albums", text: $search, maxWidth: nil)
                }
                let missing = selected.subtracting(albums.map(\.id))
                List {
                    ForEach(albums.filter { search.isEmpty || $0.title.localizedStandardContains(search) }) { album in
                        Toggle(album.title, isOn: Binding(get: { selected.contains(album.id) }, set: {
                            if $0 { selected.insert(album.id) } else { selected.remove(album.id) }
                        })).toggleStyle(.checkbox)
                    }
                    ForEach(missing.sorted(), id: \.self) { id in
                        Button("Remove unavailable album", systemImage: "minus.circle") { selected.remove(id) }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Review Photos") {
                    let endExclusive = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end))
                    let dates = includeDates ? endExclusive.map { DateInterval(start: calendar.startOfDay(for: start), end: $0) } : nil
                    do { try apply(dates, selected.sorted()); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
                    .disabled((includeDates && calendar.startOfDay(for: end) < calendar.startOfDay(for: start)) || (!includeDates && selected.isEmpty))
            }
        }.padding(22).frame(width: 575, height: 485)
        .task {
            let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard !Task.isCancelled else { return }
            if access == .authorized || access == .limited {
                albums = await Task.detached { reviewAlbums() }.value
                if albums.isEmpty { message = "No regular albums available. You can still review by date." }
            } else { message = "Allow Sjel in System Settings → Privacy & Security → Photos to browse albums." }
            loading = false
        }
    }
}

private func tripDateLabel(_ dates: DateInterval, zone: TimeZone) -> String {
    let format = DateIntervalFormatter()
    format.dateStyle = .medium
    format.timeStyle = .none
    format.timeZone = zone
    return format.string(from: dates.start, to: dates.end.addingTimeInterval(-1))
}
