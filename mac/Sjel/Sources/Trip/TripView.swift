import MapKit
import SjelKit
import SwiftUI
import UniformTypeIdentifiers

/// How the Mac fills the shared `TripModel`.
extension TripModel {
    /// The one model of the app. Every screen, answer and widget reads it, so that none shows another plan.
    static let shared = TripModel(store: SjelPaths.trips, editor: SjelPaths.tripEditor)

    func load(root: URL = SjelPaths.vault) async {
        await load { readsPlan in
            await Task.detached(priority: .userInitiated) { Notes.read(root: root, readsPlan: readsPlan, allowsMissingArrival: true) }.value
        }
    }
}

extension SjelTripSnapshot {
    /// Shows a leg beside the commute. Nil shows none.
    mutating func show(_ leg: TripLeg?) {
        updatedAt = .now
        code = leg?.code
        origin = leg?.from
        destination = leg?.to
        departs = leg?.time.starts
        isFlight = leg?.mode == .flight
        // The app does not run all the time, so a platform or delay could be old.
        (arrives, platform, platformChanged, delayMin) = (nil, nil, false, 0)
    }

    /// Changes only the leg of the widget's file.
    static func publish(_ leg: TripLeg?, customDirectory: URL? = nil) {
        let old = load(customDirectory: customDirectory)
        var new = old
        new.show(leg)
        new.updatedAt = old.updatedAt
        guard new != old else { return }
        new.updatedAt = .now
        new.save(customDirectory: customDirectory)
    }
}

/// How to get around on the running or next trip: its days, the way from stop to stop, live trains and the map.
/// The homelab owns the plan. A past trip is only a link to its note.
struct TripView: View {
    private static var saved: (trip: LoadedTrip, selection: Date?, routes: DayRoutes, cover: CGImage?)?
    @Environment(SjelNavigator.self) private var navigator: SjelNavigator?
    var trips = TripModel.shared
    @State private var isLoaded = false
    @State private var selection: Date?
    @State private var stop: String?
    @State private var refreshID = 0
    @State private var live: BookedLegLiveStatus?
    @State private var routes: DayRoutes
    @State private var usesShorterOrder = false
    @State private var cover: CGImage?
    /// The flights whose boarding pass is on this Mac.
    @State private var passLegIDs: Set<String> = []

    init(trips: TripModel = .shared) {
        self.trips = trips
        let cached = Self.saved.flatMap { $0.trip == trips.trip ? $0 : nil }
        _selection = State(initialValue: cached?.selection)
        _routes = State(initialValue: cached?.routes ?? DayRoutes())
        _cover = State(initialValue: cached?.cover)
    }

    var body: some View {
        // Reading `trip` merges the tickets, so once is enough.
        let trip = trips.trip, day = trip?.day(selection)
        Group {
            if let trip {
                HStack(spacing: 0) {
                    TripPage(trip: trip, notice: trips.notice(), live: live, cover: cover, passLegIDs: passLegIDs, routes: routes, others: others(trip), past: trips.past, trips: trips,
                             selection: $selection, stop: $stop, usesShorterOrder: $usesShorterOrder) { refreshID += 1 }
                        .frame(width: 580)
                    TripMap(plan: trip.plan, day: day, rows: day.map { rows(trip, $0) } ?? [], routes: routes, selection: $stop)
                        .clipShape(RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
                        .padding([.vertical, .trailing], SjelSpacing.l)
                }
            } else if isLoaded {
                ScrollView {
                    VStack(spacing: SjelSpacing.m) {
                        TodayPanel("No trip planned", systemImage: "suitcase") {
                            if trips.usesHomelab, let navigator { Button("Plan a Trip") { navigator.open(.web(.trips), asWebPage: true) }.buttonStyle(.sjelLink) }
                        } content: {
                            Text(trips.notice() ?? (trips.usesHomelab ? "No trip runs or comes next."
                                : "Add a trip note with date_start and date_end to the vault. Sjel then finds the way from stop to stop."))
                                .foregroundStyle(SjelText.secondary)
                        }
                        BookedLegs(legs: others(nil))
                        PastTrips(trips: trips.past)
                    }
                    .frame(maxWidth: 640)
                    .padding(SjelSpacing.l)
                    .frame(maxWidth: .infinity)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sjel.trip")
        // Its background would cover only the half with the scroll view.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if let trip { TripSourceButton(trip: trip) }
                Button("Refresh", systemImage: "arrow.clockwise") { refreshID += 1 }.keyboardShortcut("r")
            }
        }
        .task(id: refreshID) {
            await trips.load()
            isLoaded = !trips.usesHomelab || trips.copy != nil
            await trips.refresh()
            isLoaded = true
            // Today can stay closed, and its widget must not show another plan.
            SjelTripSnapshot.publish(trips.legs.nextDeparture())
        }
        .task(id: DayInput(day: day, legs: day.flatMap { trip?.legs(on: $0) } ?? [], usesShorterOrder: usesShorterOrder, refresh: refreshID)) {
            guard let trip, let day else { return }
            await routes.load(plan: trip.plan, day: day, legs: trip.legs(on: day), usesShorterOrder: usesShorterOrder)
        }
        .task(id: LiveID(leg: trip?.legs.next(live: live)?.id, refresh: refreshID)) {
            while !Task.isCancelled {
                if let leg = trips.trip?.legs.next(live: live)?.booked { live = await [leg].refreshed(live) }
                try? await Task.sleep(for: .seconds(120))
            }
        }
        .task(id: PassID(legs: trip?.legs.compactMap(\.booked) ?? [], refresh: refreshID)) {
            let flights = (trip?.legs.compactMap(\.booked) ?? []).filter { $0.mode == .flight }
            passLegIDs = await Task.detached { Set(flights.filter { BoardingPassStore.hasPass(for: $0) }.map(\.id)) }.value
        }
        .task(id: trip?.cover) { cover = await Self.thumbnail(trip?.cover) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refreshID += 1 }
        .onDisappear {
            Self.saved = trip.map { ($0, selection, routes, cover) }
        }
    }

    /// Tickets for something else than the trip. Today can show one, so this page must have it too.
    private func others(_ trip: LoadedTrip?) -> [TripLeg] {
        let shown = Set(trip?.legs.map(\.id) ?? [])
        return trips.legs.ahead().filter { !shown.contains($0.id) }
    }

    private func rows(_ trip: LoadedTrip, _ day: TripPlan.Day) -> [DayRow] {
        routes.rows(plan: trip.plan, day: day, legs: trip.legs(on: day), usesShorterOrder: usesShorterOrder)
    }

    private static func thumbnail(_ url: URL?) async -> CGImage? {
        guard let url else { return nil }
        return await Task.detached(priority: .utility) {
            CGImageSourceCreateWithURL(url as CFURL, nil).flatMap {
                CGImageSourceCreateThumbnailAtIndex($0, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1400,
                ] as CFDictionary)
            }
        }.value
    }

    /// What the ways of a day depend on.
    private struct DayInput: Equatable {
        let day: TripPlan.Day?
        let legs: [TripLeg]
        let usesShorterOrder: Bool
        let refresh: Int
    }

    private struct LiveID: Equatable {
        let leg: String?
        let refresh: Int
    }

    private struct PassID: Equatable {
        let legs: [BookedLeg]
        let refresh: Int
    }
}

/// Opens the owner of the plan: the web app, or the note when the app has no address of the homelab.
private struct TripSourceButton: View {
    let trip: LoadedTrip

    var body: some View {
        if let page = trip.homelabID.flatMap(SjelPaths.tripPage) {
            Link(destination: page) { Label("Open in Web App", systemImage: "safari") }
        } else if !trip.plan.relativePath.isEmpty {
            Button("Open in Obsidian", systemImage: "square.and.pencil") { SjelPaths.openInObsidian(trip.plan.relativePath) }
        }
    }
}

/// Trips that are over, by year. The note in the vault has the content.
private struct PastTrips: View {
    let trips: [TripPlan.Summary]
    @State private var showsAll = false

    var body: some View {
        if !trips.isEmpty {
            TodayPanel("Past trips", systemImage: "clock.arrow.circlepath", count: trips.count) {
                if trips.count > 5 { Button(showsAll ? "Show fewer" : "Show all") { showsAll.toggle() }.buttonStyle(.sjelLink) }
            } content: {
                ForEach(trips.prefix(showsAll ? trips.count : 5)) { trip in
                    Button { SjelPaths.openInObsidian(trip.relativePath) } label: {
                        HStack {
                            TodayRow(trip.title)
                            Text(trip.start, format: .dateTime.month(.abbreviated).year()).font(.callout).foregroundStyle(SjelText.secondary)
                            Image(systemName: "arrow.up.forward").font(.caption).foregroundStyle(SjelText.secondary).accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Open the note in Obsidian")
                }
            }
        }
    }
}

/// Booked legs that are not part of the trip.
private struct BookedLegs: View {
    let legs: [TripLeg]

    var body: some View {
        if !legs.isEmpty {
            TodayPanel("Booked", systemImage: "ticket", count: legs.count) {} content: {
                ForEach(legs) { leg in
                    TodayRow([leg.title, leg.route].compactMap { $0 }.joined(separator: " · "),
                             detail: "\(leg.dayText), \(leg.time.text() ?? "no time in the plan")", systemImage: leg.systemImage, tint: .accentColor)
                }
            }
        }
    }
}

/// The trip beside its map: the title, then the list of days with the selected day next to it.
struct TripPage: View {
    let trip: LoadedTrip
    /// The age of the copy, when it matters.
    var notice: String?
    var live: BookedLegLiveStatus?
    var cover: CGImage?
    var passLegIDs: Set<String> = []
    let routes: DayRoutes
    var others: [TripLeg] = []
    var past: [TripPlan.Summary] = []
    /// Takes the changes. Nil shows the trip only.
    var trips: TripModel?
    @Binding var selection: Date?
    @Binding var stop: String?
    @Binding var usesShorterOrder: Bool
    var passImported: () -> Void = {}

    var body: some View {
        ScrollView { content.padding(SjelSpacing.l) }
    }

    /// Without the scroll view, which a snapshot cannot draw.
    var content: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            header
            if let notice { Label(notice, systemImage: "clock").foregroundStyle(SjelText.secondary).accessibilityIdentifier("sjel.trip.age") }
            HStack(alignment: .top, spacing: SjelSpacing.m) {
                dayList.frame(width: 160)
                VStack(spacing: SjelSpacing.m) {
                    if let trips { TripEditNotice(trips: trips) }
                    if let leg = trip.legs.next(live: live) {
                        NextLegPanel(leg: leg, live: live, change: trip.legs.connection(after: leg, live: live), hasPass: leg.booked.map { passLegIDs.contains($0.id) } ?? false, passImported: passImported)
                    }
                    if let day = trip.day(selection) {
                        TripDayPanel(trip: trip, day: day, routes: routes, trips: trips, stop: $stop, usesShorterOrder: $usesShorterOrder)
                    }
                    if let packing = trip.packing { TripPackingGroup(packing) }
                    BookedLegs(legs: others)
                    PastTrips(trips: past)
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(trip.plan.title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
            Text(subtitle).foregroundStyle(cover == nil ? AnyShapeStyle(SjelText.secondary) : AnyShapeStyle(.white))
        }
        .foregroundStyle(cover == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
        .padding(cover == nil ? 0 : SjelSpacing.l)
        .frame(maxWidth: .infinity, minHeight: cover == nil ? nil : 150, alignment: .bottomLeading)
        .background {
            if let cover {
                Image(decorative: cover, scale: 2).resizable().scaledToFill()
                    .overlay { LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cover == nil ? 0 : SjelRadius.card, style: .continuous))
    }

    private var subtitle: String {
        let plan = trip.plan
        var style = Date.IntervalFormatStyle.interval.day().month(.abbreviated)
        style.timeZone = plan.calendar.timeZone
        let dates = style.format(plan.start..<max(plan.end, plan.start.addingTimeInterval(1)))
        return switch plan.phase() {
        case .upcoming(let days): days == 1 ? "\(dates) · tomorrow" : "\(dates) · in \(days) days"
        case .running, .past: dates
        }
    }

    private var dayList: some View {
        VStack(spacing: SjelSpacing.xs) {
            ForEach(trip.plan.days) { day in
                let isSelected = day.date == trip.day(selection)?.date
                Button {
                    selection = day.date
                    stop = nil
                } label: {
                    HStack(spacing: SjelSpacing.s) {
                        VStack(spacing: 0) {
                            Text(text(day, .dateTime.weekday(.abbreviated))).font(.callout)
                            Text(text(day, .dateTime.day())).font(.headline.monospacedDigit())
                        }
                        .frame(width: 36)
                        Text(day.title ?? "").lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(SjelSpacing.xs)
                    .frame(minHeight: 44)
                    .background(isSelected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel([text(day, Date.FormatStyle(date: .complete, time: .omitted)), day.title].compactMap { $0 }.joined(separator: ", "))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private func text(_ day: TripPlan.Day, _ style: Date.FormatStyle) -> String { TripTime.style(style, trip.plan.calendar.timeZone).format(day.date) }
}

/// The leg under way, else the next one.
private struct NextLegPanel: View {
    let leg: TripLeg
    let live: BookedLegLiveStatus?
    let change: ConnectionStatus?
    let hasPass: Bool
    let passImported: () -> Void
    @State private var choosesPass = false
    @State private var passError: String?

    var body: some View {
        let status = live?.code == leg.booked?.code ? live : nil
        TodayPanel("Next · \(leg.title)", systemImage: leg.systemImage) {} content: {
            TimelineView(.everyMinute) { context in
                Text(leg.headline(live: status, now: context.date)).font(.title3.weight(.semibold))
            }
            if let route = leg.route { Text(route).foregroundStyle(SjelText.secondary) }
            HStack(alignment: .top, spacing: SjelSpacing.l) {
                if let departs = leg.time.startText() { fact("Departs", departs) }
                if let platform = status?.platform {
                    fact(leg.mode == .flight ? "Gate" : "Platform", platform, warns: status?.platformChanged == true)
                }
                if let status, status.isLive { fact("Status", status.headline, warns: status.cancelled || status.delayMin > 0) }
                if let seat = leg.booked?.coachSeat { fact("Seat", seat) }
            }
            if let change {
                Label(change.summary, systemImage: "arrow.triangle.swap")
                    .foregroundStyle(change.verdict == .comfortable ? AnyShapeStyle(.primary) : AnyShapeStyle(.orange))
            }
            if leg.mode == .train, status?.isLive == true { Link("Rail data: Transitous", destination: RailAPI.sources).font(.callout) }
            if status?.isLive == false { Text("Schedule only. No live data right now.").foregroundStyle(SjelText.secondary) }
            if let passError { Text(passError).foregroundStyle(.red) }
            if let booked = leg.booked { buttons(booked) }
        }
        .todayHighlight(true)
    }

    private func buttons(_ booked: BookedLeg) -> some View {
        HStack {
            if let ticket = booked.ticketPDFRelativePath {
                Button("Open Ticket") { NSWorkspace.shared.open(SjelPaths.vault.appending(path: ticket)) }
                    .buttonStyle(ActionButtonStyle(isPrimary: true))
            }
            if booked.mode == .flight, !hasPass {
                Button("Add Boarding Pass…") { choosesPass = true }.buttonStyle(.sjelLink)
                    .help("Choose the .pkpass file for live gate and delay. It stays on this Mac, outside the vault.")
            }
        }
        .fileImporter(isPresented: $choosesPass, allowedContentTypes: [BoardingPass.contentType]) { result in
            switch result {
            case .failure(let error):
                passError = error.localizedDescription
            case .success(let url):
                Task {
                    do {
                        let matched = try await Task.detached(priority: .userInitiated) { () throws -> Bool in
                            let accessed = url.startAccessingSecurityScopedResource()
                            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                            let data = try Data(contentsOf: url)
                            try BoardingPassStore.save(data, info: BoardingPass.parse(pkpass: data))
                            return BoardingPassStore.hasPass(for: booked)
                        }.value
                        passError = matched ? nil : "This pass is for another flight."
                        passImported()
                    } catch {
                        passError = error.localizedDescription
                    }
                }
            }
        }
    }

    private func fact(_ label: String, _ value: String, warns: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.callout).foregroundStyle(SjelText.secondary)
            Text(value).font(.headline.monospacedDigit()).foregroundStyle(warns ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
        }
        .accessibilityElement(children: .combine)
    }
}

/// One day in the order in which it happens.
private struct TripDayPanel: View {
    let trip: LoadedTrip
    let day: TripPlan.Day
    let routes: DayRoutes
    let trips: TripModel?
    @Binding var stop: String?
    @Binding var usesShorterOrder: Bool

    var body: some View {
        let rows = routes.rows(plan: trip.plan, day: day, legs: trip.legs(on: day), usesShorterOrder: usesShorterOrder)
        let date = TripTime.style(.dateTime.weekday(.wide).day().month(.wide), trip.plan.calendar.timeZone).format(day.date)
        TodayPanel(day.title ?? date, systemImage: "calendar") {} content: {
            ForEach(rows) { row in
                if let route = row.route { RouteLine(route: route, start: row.routeStart) }
                switch row.content {
                case .leg(let leg):
                    line(leg.to.map { "\(leg.title) to \($0)" } ?? leg.title, detail: leg.timeText, systemImage: leg.systemImage)
                case .stop(let stop, let number):
                    place(stop.name, facts: [stop.time.text(), stop.summary], point: stop.point, systemImage: "\(min(number, 50)).circle")
                        .contextMenu { if let trips { TripStopMenu(stop: stop, day: day, trips: trips) } }
                case .stay(let stay):
                    place(stay.name, facts: [stay.summary], point: stay.point, systemImage: "bed.double")
                case .station(let point):
                    place(point.name, facts: [], point: point, systemImage: "tram")
                }
            }
            if routes.isLoading {
                HStack { ProgressView().controlSize(.small); Text("Finding the way…").foregroundStyle(SjelText.secondary) }
            } else if let time = routes.time, !routes.routes.isEmpty {
                Text("\(routes.totalMinutes) min on the way, looked up for \(time.formatted(date: .omitted, time: .shortened)).")
                    .foregroundStyle(SjelText.secondary)
                Link("Routes: Transitous, OpenStreetMap", destination: RailAPI.sources).font(.callout)
            }
            if routes.shorterOrder != nil {
                Toggle("Shorter order", isOn: $usesShorterOrder)
                    .help("The planned order makes a detour. This changes only what Sjel shows.")
            }
            ForEach(Array(day.notes.enumerated()), id: \.offset) { _, note in
                Label(note, systemImage: "note.text").foregroundStyle(SjelText.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if rows.isEmpty, day.notes.isEmpty { Text("Nothing planned for this day.").foregroundStyle(SjelText.secondary) }
        }
    }

    /// The name above its facts, because a time with its city needs the width.
    private func line(_ name: String, detail: String?, systemImage: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
            Image(systemName: systemImage).foregroundStyle(Color.accentColor).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).fontWeight(.medium)
                if let detail { Text(detail).foregroundStyle(SjelText.secondary) }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func place(_ name: String, facts: [String?], point: RoutePoint?, systemImage: String) -> some View {
        let facts = facts.compactMap { $0 }
        let label = line(name, detail: facts.isEmpty ? nil : facts.joined(separator: " · "), systemImage: systemImage)
        return HStack(spacing: SjelSpacing.s) {
            if point != nil {
                Button { stop = name } label: { label }.buttonStyle(.plain).help("Show on the map")
            } else {
                label.help("The plan has no coordinates for this place")
            }
            if let item = point?.mapItem {
                Button("Directions to \(name)", systemImage: "arrow.triangle.turn.up.right.circle") {
                    item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.accentColor)
                .help("Directions in Maps")
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, SjelSpacing.xs)
        .background(stop == name ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
        .padding(.horizontal, -SjelSpacing.xs)
    }
}

/// The way to the next place on one line. It opens to the single steps.
private struct RouteLine: View {
    let route: TripRoute
    /// Named when the row above is another place.
    let start: String?
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: SjelSpacing.s) {
                    Image(systemName: route.systemImage).frame(width: 20).accessibilityHidden(true)
                    Text(start.map { "From \($0): \(route.summary)" } ?? route.summary).lineLimit(start == nil ? 1 : 2)
                    if route.steps.count > 1 {
                        Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.caption).accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(route.steps.count < 2)
            .accessibilityHint(isOpen ? "Hides the steps" : "Shows the steps")
            if isOpen {
                ForEach(Array(route.steps.enumerated()), id: \.offset) { _, step in
                    Text(step.text).padding(.leading, 28)
                }
            }
        }
        .font(.callout)
        .foregroundStyle(SjelText.secondary)
        .padding(.leading, 26)
    }
}

/// All stops on Apple's map. The selected day has the numbers of its list.
private struct TripMap: View {
    private struct NumberedStop: Identifiable {
        let id: Int
        let stop: TripPlan.Stop
    }

    let plan: TripPlan
    let day: TripPlan.Day?
    let rows: [DayRow]
    let routes: DayRoutes
    @Binding var selection: String?
    @State private var camera = MapCameraPosition.automatic

    var body: some View {
        let today = rows.compactMap { row -> NumberedStop? in
            guard case .stop(let stop, let number) = row.content, stop.hasCoordinates else { return nil }
            return NumberedStop(id: number, stop: stop)
        }
        let names = Set(today.map(\.stop.name))
        Map(position: $camera, selection: $selection) {
            ForEach(plan.mappedStops.filter { !names.contains($0.name) }) { stop in
                if let point = stop.coordinate {
                    Marker(stop.name, systemImage: stop.kind == "hotel" ? "bed.double" : "mappin", coordinate: point)
                        .tint(.gray).tag(stop.name)
                }
            }
            ForEach(Array(routes.routes.values.flatMap(\.steps).enumerated()), id: \.offset) { _, step in
                MapPolyline(coordinates: step.path.map(\.coordinate))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: step.isWalk ? 3 : 5, lineCap: .round, dash: step.isWalk ? [2, 7] : []))
            }
            ForEach(today) { item in
                if let point = item.stop.coordinate {
                    Marker(item.stop.name, monogram: Text("\(item.id)"), coordinate: point).tint(Color.accentColor).tag(item.stop.name)
                }
            }
        }
        .mapControls { MapCompass(); MapScaleView(); MapZoomStepper() }
        .onChange(of: day?.date, initial: true) { frame(today.isEmpty ? plan.mappedStops : today.map(\.stop)) }
    }

    /// Fits the stops with some room around them. One stop still shows its surroundings.
    private func frame(_ stops: [TripPlan.Stop]) {
        let points = stops.compactMap(\.coordinate)
        guard let south = points.map(\.latitude).min(), let north = points.map(\.latitude).max(),
              let west = points.map(\.longitude).min(), let east = points.map(\.longitude).max() else { return }
        withAnimation {
            camera = .region(MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2),
                span: MKCoordinateSpan(latitudeDelta: max((north - south) * 1.5, 0.01), longitudeDelta: max((east - west) * 1.5, 0.01))
            ))
        }
    }
}

private extension TripPlan.Stop {
    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

private extension RoutePoint {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    var mapItem: MKMapItem {
        let item = MKMapItem(location: CLLocation(latitude: latitude, longitude: longitude), address: nil)
        item.name = name
        return item
    }
}
