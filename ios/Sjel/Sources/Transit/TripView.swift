import MapKit
import QuickLook
import SjelKit
import SwiftUI

/// Trips that are over. The note in the vault has the content, so a row only opens it.
struct PastTrips: View {
    let trips: [TripPlan.Summary]
    @Environment(Vault.self) private var vault
    @Environment(\.openURL) private var openURL
    @State private var showsAll = false

    var body: some View {
        SjelCard {
            Text("Past trips").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(trips.prefix(showsAll ? trips.count : 3)) { trip in
                Button { open(trip) } label: {
                    SjelRow(trip.title, detail: trip.start.formatted(.dateTime.month(.wide).year()), systemImage: "clock.arrow.circlepath") {
                        Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the note in Obsidian")
            }
            if trips.count > 3 {
                Button(showsAll ? "Show fewer" : "Show all \(trips.count)") { showsAll.toggle() }
            }
        }
        .accessibilityIdentifier("sjel.travel.past")
    }

    private func open(_ trip: TripPlan.Summary) {
        guard let root = vault.root else { return }
        var components = URLComponents(string: "obsidian://open")
        components?.queryItems = [URLQueryItem(name: "vault", value: root.lastPathComponent), URLQueryItem(name: "file", value: trip.relativePath)]
        if let url = components?.url { openURL(url) }
    }
}

/// One line for a trip that does not run now. It opens the trip.
struct TripRow: View {
    let trip: LoadedTrip

    var body: some View {
        SjelCard {
            SjelRow(trip.plan.title, detail: detail, systemImage: "suitcase") {
                SjelChevron()
            }
        }
    }

    private var detail: String {
        let dates = TripView.dates(trip.plan)
        return switch trip.plan.phase() {
        case .upcoming(let days): days == 1 ? "Tomorrow · \(dates)" : "In \(days) days · \(dates)"
        case .running: dates
        case .past: dates
        }
    }
}

extension TripPlan {
    /// A date on the clock of the trip, so its days keep their names when the iPhone is in another time zone.
    func text(_ date: Date, _ style: Date.FormatStyle) -> String { TripTime.style(style, calendar.timeZone).format(date) }
}

/// Only the running or next trip lives on this phone. Other search results have their own web page.
struct TripPage: View {
    let id: String
    let trips: TripModel
    let tracker: TripTracker
    @Environment(Vault.self) private var vault
    @State private var ticket: URL?
    @State private var ticketProblem: String?

    var body: some View {
        Group {
            if let trip = trips.trip, trip.homelabID == id {
                ScrollView {
                    VStack(spacing: SjelSpacing.m) {
                        if let notice = trips.notice() {
                            Label(notice, systemImage: "clock.arrow.circlepath").font(.subheadline)
                        }
                        if let ticketProblem {
                            Label(ticketProblem, systemImage: "exclamationmark.triangle")
                        }
                        TripView(trip: trip, status: tracker.status, trackedLegID: tracker.tracked?.leg?.id,
                                 openTicket: openTicket,
                                 track: { leg in Task { await tracker.track(leg) } }, trips: trips)
                    }
                    .padding(SjelSpacing.l)
                }
                .sjelBackdrop(hour: TodayClock.hour)
                .quickLookPreview($ticket)
            } else if trips.isLoaded {
                SjelWebScreen(server: Vault.webApp, startAt: ["trips", id])
                    .toolbarVisibility(.hidden, for: .tabBar)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Trip")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func openTicket(_ path: String) {
        ticketProblem = nil
        do { ticket = try vault.ticketCopy(path) }
        catch { ticketProblem = error.localizedDescription }
    }
}

/// The trip: what is next, then one day at a time. Hold a stop to move it to another day. A time that the plan does not know is not shown.
struct TripView: View {
    let trip: LoadedTrip
    /// Live data for the tracked leg, when there is any.
    var status: BookedLegLiveStatus?
    var trackedLegID: String?
    let openTicket: (String) -> Void
    let track: (BookedLeg) -> Void
    let trips: TripModel

    @Environment(Vault.self) private var vault
    @State private var selection: Date?
    @State private var cover: UIImage?
    @State private var live: BookedLegLiveStatus?
    @State private var routes = DayRoutes()
    @State private var usesShorterOrder = false

    private var day: TripPlan.Day? {
        trip.day(selection)
    }

    var body: some View {
        VStack(spacing: SjelSpacing.m) {
            if let leg = trip.legs.next(live: live) { nextCard(leg) }
            header
            TripEditNotice(trips: trips)
            dayStrip
            if let day { dayCard(day) }
            if let packing = trip.packing { TripPackingGroup(packing) }
        }
        .task(id: trip.cover) { await loadCover() }
        .task(id: day.map { DayInput(day: $0, legs: trip.legs(on: $0), usesShorterOrder: usesShorterOrder) }) {
            guard let day, !ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
            await routes.load(plan: trip.plan, day: day, legs: trip.legs(on: day), usesShorterOrder: usesShorterOrder)
        }
        .task(id: trip.legs.next(live: live)?.id) {
            while !Task.isCancelled {
                if let leg = trip.legs.next(live: live)?.booked { live = await [leg].refreshed(live) }
                try? await Task.sleep(for: .seconds(120))
            }
        }
    }

    /// What the ways of a day depend on.
    private struct DayInput: Equatable {
        let day: TripPlan.Day
        let legs: [TripLeg]
        let usesShorterOrder: Bool
    }

    private func rows(_ day: TripPlan.Day) -> [DayRow] {
        routes.rows(plan: trip.plan, day: day, legs: trip.legs(on: day), usesShorterOrder: usesShorterOrder)
    }

    // MARK: - Next

    private func nextCard(_ leg: TripLeg) -> some View {
        let live = [live, status].compactMap { $0 }.first { $0.code == leg.code }
        return SjelCard {
            Label("Next · \(leg.title)", systemImage: leg.systemImage)
                .font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                TimelineView(.everyMinute) { context in
                    Text(leg.headline(now: context.date)).font(.title2.weight(.bold))
                }
                if let route = leg.route { Text(route).foregroundStyle(SjelText.secondary) }
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: SjelSpacing.xl) { facts(leg, live: live) }
                VStack(alignment: .leading, spacing: SjelSpacing.s) { facts(leg, live: live) }
            }
            if let change = trip.legs.connection(after: leg, live: live) {
                Label(change.summary, systemImage: "arrow.triangle.swap").font(.subheadline)
                    .foregroundStyle(change.verdict == .comfortable ? AnyShapeStyle(.primary) : AnyShapeStyle(.orange))
            }
            if leg.mode == .train, live?.isLive == true { Link("Rail data: Transitous", destination: RailAPI.sources).font(.caption) }
            if let booked = leg.booked {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: SjelSpacing.s) { buttons(booked) }
                    VStack(spacing: SjelSpacing.s) { buttons(booked) }
                }
            }
        }
        .accessibilityIdentifier("sjel.trip.next")
    }

    @ViewBuilder private func facts(_ leg: TripLeg, live: BookedLegLiveStatus?) -> some View {
        if let platform = live?.platform { fact(leg.mode == .flight ? "Gate" : "Platform", platform, warns: live?.platformChanged == true) }
        if let departs = leg.time.startText() { fact("Departs", departs) }
        if let arrives = leg.time.endText() { fact("Arrives", arrives) }
        if let live, live.isLive {
            fact("Status", live.cancelled ? "Cancelled" : live.delayMin > 0 ? "+\(live.delayMin) min" : "On time",
                 warns: live.cancelled || live.delayMin > 0)
        }
        if let seat = leg.booked?.coachSeat { fact("Seat", seat) }
    }

    private func fact(_ label: String, _ value: String, warns: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(SjelText.secondary)
            Text(value).font(.headline.monospacedDigit()).foregroundStyle(warns ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func buttons(_ leg: BookedLeg) -> some View {
        let isTracked = leg.id == trackedLegID
        if let ticket = leg.ticketPDFRelativePath {
            Button { openTicket(ticket) } label: { Text("Open Ticket").frame(maxWidth: .infinity) }.buttonStyle(.sjelProminent)
            if !isTracked { Button { track(leg) } label: { Text("Track Trip").frame(maxWidth: .infinity) }.buttonStyle(.glass) }
        } else if !isTracked {
            Button { track(leg) } label: { Text("Track Trip").frame(maxWidth: .infinity) }.buttonStyle(.sjelProminent)
        }
    }

    // MARK: - Header and days

    static func dates(_ plan: TripPlan) -> String {
        var style = Date.IntervalFormatStyle.interval.day().month(.abbreviated)
        style.timeZone = plan.calendar.timeZone
        return style.format(plan.start..<max(plan.end, plan.start.addingTimeInterval(1)))
    }

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text(trip.plan.title).font(.title3.weight(.bold))
                Text(Self.dates(trip.plan)).font(.subheadline)
            }
            Spacer(minLength: SjelSpacing.s)
            if !trip.plan.mappedStops.isEmpty {
                NavigationLink { TripMapView(plan: trip.plan, day: day, rows: day.map(rows) ?? [], routes: routes) } label: { Label("Map", systemImage: "map") }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("sjel.trip.map")
            }
        }
        .foregroundStyle(cover == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
        .padding(SjelSpacing.l)
        .frame(maxWidth: .infinity, minHeight: cover == nil ? nil : 140, alignment: .bottom)
        .background {
            if let cover {
                Image(uiImage: cover).resizable().scaledToFill()
                    .overlay { LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom) }
                    .accessibilityHidden(true)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: SjelRadius.tile, style: .continuous))
        .background { if cover == nil { Color.clear.sjelTileSurface() } }
    }

    private var dayStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: SjelSpacing.xs) {
                    ForEach(trip.plan.days) { item in
                        let isSelected = item.date == day?.date
                        Button { selection = item.date } label: {
                            VStack(spacing: 2) {
                                Text(trip.plan.text(item.date, .dateTime.weekday(.abbreviated))).font(.caption)
                                Text(trip.plan.text(item.date, .dateTime.day())).font(.headline.monospacedDigit())
                            }
                            .frame(minWidth: 48, minHeight: 52)
                            .foregroundStyle(isSelected ? AnyShapeStyle(SjelText.onAccent) : AnyShapeStyle(.primary))
                            .background(isSelected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(trip.plan.text(item.date, Date.FormatStyle(date: .complete, time: .omitted)))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onAppear { if let day { proxy.scrollTo(day.id, anchor: .center) } }
        }
    }

    private func dayCard(_ day: TripPlan.Day) -> some View {
        let rows = rows(day)
        return SjelCard {
            Text(day.title ?? trip.plan.text(day.date, .dateTime.weekday(.wide).day().month(.wide)))
                .font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(rows) { row in
                if let route = row.route { RouteLine(route: route, start: row.routeStart) }
                switch row.content {
                case .leg(let leg):
                    SjelRow(leg.to.map { "\(leg.title) to \($0)" } ?? leg.title, detail: leg.timeText, systemImage: leg.systemImage) { EmptyView() }
                case .stop(let stop, let number):
                    placeRow(stop.name, facts: [stop.time.text(), stop.summary], point: stop.point, systemImage: "\(min(number, 50)).circle")
                        .contentShape(Rectangle())
                        .contextMenu { TripStopMenu(stop: stop, day: day, trips: trips) }
                        .accessibilityIdentifier("sjel.trip.stop.\(number)")
                case .stay(let stay):
                    placeRow(stay.name, facts: [stay.summary], point: stay.point, systemImage: "bed.double")
                case .station(let point):
                    placeRow(point.name, facts: [], point: point, systemImage: "tram")
                }
            }
            if routes.isLoading {
                HStack { ProgressView(); Text("Finding the way…").foregroundStyle(SjelText.secondary) }
            } else if let time = routes.time, !routes.routes.isEmpty {
                Text("\(routes.totalMinutes) min on the way, looked up for \(time.formatted(date: .omitted, time: .shortened)).")
                    .font(.footnote).foregroundStyle(SjelText.secondary)
                Link("Routes: Transitous, OpenStreetMap", destination: RailAPI.sources).font(.footnote)
            }
            if routes.shorterOrder != nil { Toggle("Shorter order", isOn: $usesShorterOrder) }
            ForEach(Array(day.notes.enumerated()), id: \.offset) { _, note in SjelRow(note, systemImage: "note.text") { EmptyView() } }
            if rows.isEmpty, day.notes.isEmpty {
                Text("Nothing planned for this day.").foregroundStyle(SjelText.secondary)
            }
        }
    }

    private func placeRow(_ name: String, facts: [String?], point: RoutePoint?, systemImage: String) -> some View {
        let facts = facts.compactMap { $0 }
        return SjelRow(name, detail: facts.isEmpty ? nil : facts.joined(separator: " · "), systemImage: systemImage) {
            if let item = point?.mapItem {
                Button("Directions", systemImage: "arrow.triangle.turn.up.right.circle") { item.openInMaps(launchOptions: [
                    MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault,
                ]) }
                .labelStyle(.iconOnly).font(.title3)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Directions to \(name)")
            }
        }
    }

    private func loadCover() async {
        guard let url = trip.cover, let root = vault.root else { return }
        cover = await Task.detached(priority: .utility) {
            let data = try? Vault.withAccess(root: root) { _ in try Data(contentsOf: url) }
            return data.flatMap { UIImage(data: $0) }?.preparingThumbnail(of: CGSize(width: 1200, height: 900))
        }.value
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
        .font(.subheadline)
        .foregroundStyle(SjelText.secondary)
        .padding(.leading, 26)
    }
}

/// The stops of the trip on Apple's map. The selected day has the numbers of its list.
struct TripMapView: View {
    private struct NumberedStop: Identifiable {
        let id: Int
        let stop: TripPlan.Stop
    }

    let plan: TripPlan
    let day: TripPlan.Day?
    let rows: [DayRow]
    let routes: DayRoutes

    var body: some View {
        let today = rows.compactMap { row -> NumberedStop? in
            guard case .stop(let stop, let number) = row.content, stop.hasCoordinates else { return nil }
            return NumberedStop(id: number, stop: stop)
        }
        let names = Set(today.map(\.stop.name))
        Map {
            ForEach(plan.mappedStops.filter { !names.contains($0.name) }) { stop in
                if let point = stop.coordinate {
                    Marker(stop.name, systemImage: stop.kind == "hotel" ? "bed.double" : "mappin", coordinate: point).tint(.gray)
                }
            }
            ForEach(Array(routes.routes.values.flatMap(\.steps).enumerated()), id: \.offset) { _, step in
                MapPolyline(coordinates: step.path.map(\.coordinate))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: step.isWalk ? 3 : 5, lineCap: .round, dash: step.isWalk ? [2, 7] : []))
            }
            ForEach(today) { item in
                if let point = item.stop.coordinate {
                    Marker(item.stop.name, monogram: Text("\(item.id)"), coordinate: point).tint(Color.accentColor)
                }
            }
        }
        .mapControls { MapCompass(); MapScaleView() }
        .navigationTitle(day?.title ?? plan.title)
        .navigationBarTitleDisplayMode(.inline)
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
