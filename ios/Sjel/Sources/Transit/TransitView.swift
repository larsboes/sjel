import QuickLook
import SjelKit
import SwiftUI

struct TransitView: View {
    @Environment(Vault.self) var vault
    let trips: TripModel
    let tracker: TripTracker
    /// Loads the trips again, for Today and the widget too.
    let reload: () async -> Void
    let onOpenBike: () -> Void
    var onOpenArrivalAlarm: ((BookedLeg) -> Void)? = nil
    @State private var originText = TransitConfig.current.places.first?.label ?? ""
    @State private var destinationText = TransitConfig.current.places.dropFirst().first?.label ?? ""
    @State private var useArriveBy = false
    @State private var arriveByTime = Date().addingTimeInterval(90 * 60)
    @State private var confidenceTarget = 90
    @State private var result: TransitSearchResult?
    @State private var loading = false
    @State private var locating = false
    @State private var errorMessage: String?
    @State private var showingImporter = false
    @State private var previewPDFURL: URL?
    @State private var loggedSummary: String?
    @State private var locator = TransitLocationFetcher()

    private var trip: LoadedTrip? { trips.trip }
    private var isTravelling: Bool { trip?.plan.phase() == .running }

    /// Legs that the tracked card and the running trip do not show already.
    private var otherLegs: [TripLeg] {
        let shown = isTravelling ? Set(trip?.legs.map(\.id) ?? []) : []
        return trips.legs.filter { leg in !shown.contains(leg.id) && !(leg.booked.map(tracker.isTracking) ?? false) }
    }

    private func tripView(_ trip: LoadedTrip) -> some View {
        TripView(trip: trip, status: tracker.status, trackedLegID: tracker.tracked?.leg?.id,
                 openTicket: { openTicketPDF(relativePath: $0) },
                 track: { leg in Task { await tracker.track(leg) } }, trips: trips)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SjelSpacing.m) {
                if let tracked = tracker.tracked { trackedCard(tracked) }
                if let loggedSummary {
                    notice(loggedSummary, systemImage: "checkmark.circle.fill", tint: .green)
                }
                if let text = trips.notice() {
                    notice(text, systemImage: "clock.arrow.circlepath", tint: .orange).accessibilityIdentifier("sjel.travel.age")
                }
                ForEach(trips.tickets) { ticketNotice($0) }
                if isTravelling, let trip { tripView(trip) }
                if !otherLegs.isEmpty {
                    myTripsSection
                }
                if !isTravelling, let trip {
                    NavigationLink {
                        if let id = trip.homelabID {
                            TripPage(id: id, trips: trips, tracker: tracker)
                        } else {
                            ScrollView { tripView(trip).padding(SjelSpacing.l) }
                                .sjelBackdrop(hour: TodayClock.hour)
                                .navigationTitle("Trip")
                                .navigationBarTitleDisplayMode(.inline)
                        }
                    } label: { TripRow(trip: trip) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("sjel.travel.trip")
                }
                bikeCard
                searchCard
                if let errorMessage {
                    notice(errorMessage, systemImage: "exclamationmark.triangle.fill", tint: .red)
                }
                if let result {
                    if let closedRoad = result.closedRoad {
                        notice("The \(closedRoad) is closed. Buses count ×\(String(format: "%.1f", result.congestionFactor)) slower.",
                               systemImage: "exclamationmark.triangle.fill", tint: .orange)
                    }
                    VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                        Text("\(result.origin.name) → \(result.destination.name)")
                            .font(.headline).accessibilityAddTraits(.isHeader)
                        Text(result.headline).font(.subheadline).foregroundStyle(SjelText.secondary)
                    }
                    .padding(.horizontal, SjelSpacing.xs)

                    ForEach(result.routes) { route in
                        routeCard(route)
                    }
                }
                if !trips.past.isEmpty { PastTrips(trips: trips.past) }
                NavigationLink { WebAreaPage(area: .trips) } label: {
                    SjelCard { SjelRow(SjelWebArea.trips.title, detail: "Plan a trip day by day.", systemImage: SjelWebArea.trips.symbol) { SjelChevron() } }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sjel.travel.planner")
            }
            .padding(SjelSpacing.l)
        }
        .refreshable { await reload() }
        .sjelBackdrop(hour: TodayClock.hour)
        .navigationTitle("Travel")
        .toolbarTitleDisplayMode(.inlineLarge)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showingImporter = true
                } label: {
                    Image(systemName: "ticket.fill")
                }
                .accessibilityLabel("Import Ticket")
            }
        }
        .sheet(isPresented: $showingImporter) {
            TicketImportSheet { result in
                loggedSummary = result == TicketImport.waits ? nil : result
                Task { await reload() }
            }
            .environment(vault)
        }
        .quickLookPreview($previewPDFURL)
        .task { await trips.load(vault: vault) }
        // Search alternatives once, when the Zugbindung first lifts, not on every refresh.
        .onChange(of: tracker.status?.zugbindungLifted == true) { _, lifted in
            guard lifted, let leg = tracker.tracked?.leg, leg.mode == .train else { return }
            (originText, destinationText) = (leg.origin, leg.destination)
            Task { await runSearch() }
        }
    }

    private func notice(_ text: String, systemImage: String, tint: Color) -> some View {
        SjelCard(padding: SjelSpacing.m) {
            Label { Text(text) } icon: { Image(systemName: systemImage).foregroundStyle(tint) }.font(.subheadline)
        }
    }

    /// A ticket that is in no trip yet. A saved one shows as a leg of its trip.
    @ViewBuilder private func ticketNotice(_ ticket: Ticket) -> some View {
        switch ticket.state {
        case .saved: EmptyView()
        case .waiting: notice("\(ticket.summary) waits on this iPhone until the homelab answers.", systemImage: "ticket", tint: .orange)
        case .refused(let reason):
            SjelCard(padding: SjelSpacing.m) {
                Label { Text(ticket.summary).font(.subheadline.weight(.semibold)) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                Text(reason).font(.subheadline).foregroundStyle(SjelText.secondary)
                HStack(spacing: SjelSpacing.s) {
                    Button("Try Again") { Task { await trips.retry(ticket) } }
                    Button("Discard", role: .destructive) { Task { await trips.discard(ticket) } }
                }
                .buttonStyle(.glass)
            }
        }
    }

    private var bikeCard: some View {
        Button(action: onOpenBike) {
            SjelCard {
                SjelRow("Bike", detail: "Gears, assist and bell", systemImage: "bicycle") {
                    SjelChevron()
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sjel.travel.bike")
    }

    private var myTripsSection: some View {
        SjelCard {
            Text("Booked").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(otherLegs.prefix(4)) { leg in
                Divider()
                VStack(alignment: .leading, spacing: SjelSpacing.s) {
                    SjelRow([leg.title, leg.route].compactMap { $0 }.joined(separator: " · "), detail: Self.detail(leg), systemImage: leg.systemImage)
                    if let booked = leg.booked {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: SjelSpacing.s) { bookedButtons(booked) }
                            VStack(alignment: .leading, spacing: SjelSpacing.s) { bookedButtons(booked) }
                        }
                    }
                }
            }
        }
    }

    private static func detail(_ leg: TripLeg) -> String {
        ["\(leg.dayText), \(leg.time.text() ?? "no time in the plan")", leg.booked?.coachSeat, leg.booked?.bookingRef.map { "Ref \($0)" }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private func bookedButtons(_ leg: BookedLeg) -> some View {
        if let ticket = leg.ticketPDFRelativePath {
            Button("Open Ticket", systemImage: "doc.text") { openTicketPDF(relativePath: ticket) }.buttonStyle(.glass)
        }
        Button("Track Trip", systemImage: "dot.radiowaves.left.and.right") { Task { await tracker.track(leg) } }.buttonStyle(.glass)
    }

    private func openTicketPDF(relativePath: String) {
        do {
            previewPDFURL = try vault.ticketCopy(relativePath)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var searchCard: some View {
        SjelCard {
            Text("Find a route").font(.headline).accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(Color.accentColor)
                        TextField("From (station or place)", text: $originText)
                            .textFieldStyle(.plain)
                            .font(.subheadline)
                        Button {
                            Task { await useCurrentLocation() }
                        } label: {
                            if locating {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "location.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .disabled(locating)
                        .accessibilityLabel("Use current location")
                    }
                    .padding(.horizontal, SjelSpacing.m)
                    .frame(minHeight: 44)
                    .background(SjelSurface.inset, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))

                    HStack(spacing: 6) {
                        Image(systemName: "mappin.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        TextField("To (station or place)", text: $destinationText)
                            .textFieldStyle(.plain)
                            .font(.subheadline)
                    }
                    .padding(.horizontal, SjelSpacing.m)
                    .frame(minHeight: 44)
                    .background(SjelSurface.inset, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                }

                Button {
                    swap(&originText, &destinationText)
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.caption.weight(.semibold))
                        .frame(width: 44, height: 96)
                        .background(SjelSurface.inset, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Swap origin and destination")
            }

            if TransitConfig.current.places.isEmpty {
                Text(TransitConfig.setupHint).font(.footnote).foregroundStyle(SjelText.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(TransitConfig.current.places, id: \.label) { place in
                        Button(place.label) {
                            destinationText = place.label
                        }
                        .font(.subheadline)
                        .padding(.horizontal, SjelSpacing.m)
                        .frame(minHeight: 36)
                        .background(SjelSurface.inset, in: Capsule())
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack {
                Toggle("Arrive by", isOn: $useArriveBy)
                    .font(.subheadline)
                if useArriveBy {
                    DatePicker("", selection: $arriveByTime, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                    Picker("Confidence", selection: $confidenceTarget) {
                        Text("P90").tag(90)
                        Text("P95").tag(95)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 96)
                }
            }

            // One prominent button per screen: a trip under way has its own.
            if isTravelling || tracker.tracked != nil {
                searchButton.buttonStyle(.glass)
            } else {
                searchButton.buttonStyle(.sjelProminent)
            }
        }
    }

    private var searchButton: some View {
        Button { Task { await runSearch() } } label: {
            HStack {
                if loading { ProgressView().controlSize(.small) }
                Text(loading ? "Comparing routes…" : "Find Route").font(.headline)
            }
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .disabled(loading || originText.isEmpty || destinationText.isEmpty)
        .accessibilityIdentifier("sjel.travel.search")
    }

    private func routeCard(_ route: ScoredTransitRoute) -> some View {
        let (label, tint): (String, Color) = switch route.status {
        case .recommended: ("Best", .green)
        case .meetsDeadline: ("On time", .green)
        case .ok: ("Possible", .accentColor)
        case .risky: ("Risky", .orange)
        case .avoid: ("Avoid", .red)
        }
        let isTracked = tracker.tracked?.leg == nil && tracker.tracked?.route.id == route.id
        return SjelCard(spacing: SjelSpacing.s) {
            ViewThatFits(in: .horizontal) {
                HStack { Text(route.legsSummary).font(.headline).lineLimit(1); Spacer(); SjelStatusPill(text: label, tint: tint) }
                VStack(alignment: .leading) { Text(route.legsSummary).font(.headline); SjelStatusPill(text: label, tint: tint) }
            }
            if let departure = route.departure, let arrival = route.arrival {
                Text("\(departure.formatted(date: .omitted, time: .shortened)) → \(arrival.formatted(date: .omitted, time: .shortened))")
                    .font(.title3.weight(.semibold).monospacedDigit())
            }
            Text(["\(route.p90Min) min in 9 of 10 cases", "transfers \(route.transferConfidencePct)% safe",
                  route.exclusiveTrack ? "rail only" : "with bus"].joined(separator: " · "))
                .font(.subheadline).foregroundStyle(SjelText.secondary)
            if let weakest = route.weakestTransfer {
                Label { Text("Weakest transfer: \(weakest)") } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                    .font(.subheadline)
            }
            ForEach(route.reasons, id: \.self) { Text($0).font(.footnote).foregroundStyle(SjelText.secondary) }
            if isTracked {
                SjelStatusPill(text: "Tracking", systemImage: "dot.radiowaves.left.and.right", tint: .accentColor)
            } else {
                Button("Track Trip", systemImage: "dot.radiowaves.left.and.right") {
                    loggedSummary = nil
                    Task {
                        await tracker.track(route, from: result?.origin.name ?? originText, to: result?.destination.name ?? destinationText)
                    }
                }
                .buttonStyle(.glass)
            }
        }
    }

    // MARK: - The tracked trip

    private func trackedCard(_ trip: TripTracker.Tracked) -> some View {
        let isAtRisk = trip.route.transferConfidencePct < 50
        return SjelCard {
            Label { Text(isAtRisk ? "At risk · \(trip.route.legsSummary)" : "Tracking · \(trip.route.legsSummary)") } icon: {
                Image(systemName: isAtRisk ? "exclamationmark.triangle.fill" : "dot.radiowaves.left.and.right")
                    .foregroundStyle(isAtRisk ? Color.orange : Color.accentColor)
            }
            .font(.subheadline.weight(.semibold))
            VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                if let arrival = tracker.status?.expectedArrival ?? trip.leg?.arrives ?? trip.route.p90Arrival {
                    Text("Arrives \(TripTime(ends: arrival, endZone: trip.leg?.arrivesZone).endText() ?? "")\(Calendar.current.isDateInToday(arrival) ? "" : ", \(arrival.formatted(date: .abbreviated, time: .omitted))")").font(.title2.weight(.bold))
                }
                Text("\(trip.origin) → \(trip.destination)").foregroundStyle(SjelText.secondary)
                if let leg = trip.leg {
                    Text(TripTracker.statusLine(leg: leg, live: tracker.status)).font(.subheadline)
                } else {
                    Text("Transfers \(trip.route.transferConfidencePct)% safe").font(.subheadline)
                }
            }
            if let status = tracker.status, let hint = status.zugbindungHint {
                Label {
                    Text(status.cancelled ? "The train is cancelled. Look for another one in DB Navigator." : "\(hint) Check it in DB Navigator.")
                } icon: {
                    Image(systemName: "arrow.triangle.swap").foregroundStyle(.orange)
                }
                .font(.subheadline)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: SjelSpacing.s) { trackedButtons(trip) }
                VStack(alignment: .leading, spacing: SjelSpacing.s) { trackedButtons(trip) }
            }
        }
        .accessibilityIdentifier("sjel.travel.tracked")
    }

    @ViewBuilder private func trackedButtons(_ trip: TripTracker.Tracked) -> some View {
        let arrived = Button("Arrived", systemImage: "checkmark") {
            Task {
                do {
                    loggedSummary = try await tracker.arrive()
                    errorMessage = nil
                    await reload()
                } catch { errorMessage = error.localizedDescription }
            }
        }
        // Not before the departure. A trip on this page has its own prominent button.
        if (trip.route.departure ?? trip.startedAt) <= .now {
            if isTravelling { arrived.buttonStyle(.glass) } else { arrived.buttonStyle(.sjelProminent) }
        }
        if let ticket = trip.leg?.ticketPDFRelativePath {
            Button("Open Ticket", systemImage: "doc.text") { openTicketPDF(relativePath: ticket) }.buttonStyle(.glass)
        }
        if let onOpenArrivalAlarm, let leg = trip.leg, tracker.status?.cancelled != true,
           HeadphoneAlarmView.wakeMinutes(for: leg) != nil {
            Button("Wake me", systemImage: "bell.and.waves.left.and.right") { onOpenArrivalAlarm(leg) }
                .buttonStyle(.glass)
                .accessibilityLabel("Wake me before arrival")
        }
        Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh(trip) } }.buttonStyle(.glass).disabled(loading)
        Button("Stop") { Task { await tracker.end() } }.buttonStyle(.glass)
    }

    private func refresh(_ trip: TripTracker.Tracked) async {
        if let leg = trip.leg { return await tracker.track(leg) }
        (originText, destinationText) = (trip.origin, trip.destination)
        await runSearch()
        if errorMessage == nil, let best = result?.routes.first { await tracker.replaceRoute(best) }
    }

    private func useCurrentLocation() async {
        locating = true
        errorMessage = nil
        do {
            let coord = try await locator.requestCurrentCoordinate()
            let nearest = try await RailAPI.nearestStation(latitude: coord.latitude, longitude: coord.longitude)
            originText = nearest.name
        } catch {
            errorMessage = error.localizedDescription
        }
        locating = false
    }

    private func runSearch() async {
        loading = true
        errorMessage = nil
        do {
            result = try await TransitReliabilityEngine.searchReliable(
                originQuery: originText,
                destinationQuery: destinationText,
                arriveBy: useArriveBy ? arriveByTime : nil,
                confidenceTarget: confidenceTarget
            )
        } catch {
            errorMessage = error.localizedDescription
        }
        loading = false
    }
}

extension Vault {
    func ticketCopy(_ link: TicketLink) throws -> URL {
        guard try withAccess({ link.file(in: $0) }) != nil else { throw TicketImport.Problem(link.missing) }
        return try ticketCopy(link.path)
    }

    func ticketCopy(_ relativePath: String) throws -> URL {
        try withAccess { root in
            let source = root.appendingPathComponent(relativePath)
            guard FileManager.default.fileExists(atPath: source.path) else {
                throw NSError(domain: "Transit", code: 404, userInfo: [NSLocalizedDescriptionKey: "Ticket PDF not downloaded yet: \(relativePath)"])
            }
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent(source.lastPathComponent)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: source, to: dest)
            return dest
        }
    }
}
