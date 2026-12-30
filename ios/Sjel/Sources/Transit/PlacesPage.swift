import CoreLocation
import MapKit
import SjelKit
import SwiftUI

/// A saved place parsed from `RecordStore` (`places`). Mirrors `placeOf` in `web/src/lib/server/trips/vault.ts`.
struct SavedPlace: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let kind: String
    let summary: String
    let city: String
    let country: String
    let address: String
    let note: String
    let url: URL?
    let coordinate: CLLocationCoordinate2D?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id &&
            lhs.name == rhs.name &&
            lhs.kind == rhs.kind &&
            lhs.summary == rhs.summary &&
            lhs.city == rhs.city &&
            lhs.country == rhs.country &&
            lhs.address == rhs.address &&
            lhs.note == rhs.note &&
            lhs.url == rhs.url &&
            lhs.coordinate?.latitude == rhs.coordinate?.latitude &&
            lhs.coordinate?.longitude == rhs.coordinate?.longitude
    }

    var locationLine: String {
        [city, country].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var subtitle: String {
        [kind.isEmpty ? nil : kind.capitalized, locationLine.isEmpty ? nil : locationLine]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    var symbol: String {
        switch kind.lowercased() {
        case "hotel", "stay", "accommodation": "bed.double.fill"
        case "station", "transit", "airport": "tram.fill"
        case "restaurant", "food", "dinner": "fork.knife"
        case "cafe", "coffee", "bakery": "cup.and.saucer.fill"
        case "bar", "pub": "wineglass.fill"
        case "museum", "gallery": "building.columns.fill"
        case "park", "nature", "viewpoint": "leaf.fill"
        case "shop", "store", "market": "bag.fill"
        default: "mappin.circle.fill"
        }
    }

    static func cached(_ id: String, in store: RecordStore) async throws -> SavedPlace? {
        try await store.records(.places).first { $0.id == id }.map(parse)
    }

    static func parse(_ record: SharedRecord) -> SavedPlace {
        func text(_ key: String) -> String {
            (record.fields[key]?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let rawURL = text("url")
        let parsedURL: URL? = if let url = URL(string: rawURL),
                                 let scheme = url.scheme?.lowercased(),
                                 scheme == "http" || scheme == "https" {
            url
        } else {
            nil
        }
        return SavedPlace(
            id: record.id,
            name: record.name,
            kind: text("kind"),
            summary: text("summary"),
            city: text("city"),
            country: text("country"),
            address: text("address"),
            note: record.text.trimmingCharacters(in: .whitespacesAndNewlines),
            url: parsedURL,
            coordinate: parseCoordinates(record.fields["coordinates"])
        )
    }

    static func parseCoordinates(_ value: RecordValue?) -> CLLocationCoordinate2D? {
        guard let value else { return nil }
        let raw: String = switch value {
        case .list(let items): items.compactMap(\.text).joined(separator: " ")
        default: value.text ?? ""
        }
        let numbers = raw.matches(of: /-?\d+(?:\.\d+)?/).compactMap { Double($0.output) }
        guard numbers.count == 2 else { return nil }
        let (lat, lon) = (numbers[0], numbers[1])
        guard abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    func matches(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let needle = trimmed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        return [name, kind, city, country, address, summary].contains {
            $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).contains(needle)
        }
    }
}

/// Read-only list of saved places from the homelab `RecordStore`, with offline cache, kind filter, MapKit preview, and Directions.
struct PlacesPage: View {
    let store: RecordStore?
    @State private var places: [SavedPlace] = []
    @State private var selectedKind: String?
    @State private var search = ""
    @State private var errorMessage: String?
    @State private var loading = false

    private var kinds: [String] {
        Array(Set(places.map(\.kind).filter { !$0.isEmpty })).sorted()
    }

    private var filtered: [SavedPlace] {
        places.filter { place in
            (selectedKind == nil || place.kind == selectedKind) && place.matches(search)
        }
    }

    var body: some View {
        SjelGroupPage(hour: TodayClock.hour) {
            if let errorMessage {
                SjelGroup {
                    SjelGroupLine(errorMessage, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                }
            }
            if store == nil {
                ContentUnavailableView(
                    "Homelab Not Set Up",
                    systemImage: "mappin.slash",
                    description: Text("Connect the Sjel homelab app to see saved places.")
                )
            } else if places.isEmpty, !loading {
                ContentUnavailableView(
                    "No Saved Places",
                    systemImage: "mappin.and.ellipse",
                    description: Text("Pull down to refresh from the homelab.")
                )
            } else {
                if kinds.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        GlassEffectContainer(spacing: 0) {
                            HStack(spacing: SjelSpacing.s) {
                                SjelChip("All", count: "\(places.count)", size: .compact, isSelected: selectedKind == nil) {
                                    selectedKind = nil
                                }
                                ForEach(kinds, id: \.self) { kind in
                                    let count = places.count { $0.kind == kind }
                                    SjelChip(kind.capitalized, count: "\(count)", size: .compact, isSelected: selectedKind == kind) {
                                        selectedKind = selectedKind == kind ? nil : kind
                                    }
                                }
                            }
                        }
                    }
                }
                if filtered.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    SjelGroup {
                        ForEach(filtered) { place in
                            NavigationLink {
                                PlaceDetailPage(place: place)
                            } label: {
                                SjelGroupRow(
                                    place.name,
                                    detail: place.subtitle.isEmpty ? nil : place.subtitle,
                                    systemImage: place.symbol
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .navigationTitle("Places")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $search, prompt: "Search places")
        .refreshable { await reload() }
        .task {
            await loadLocal()
            await reload()
        }
    }

    private func loadLocal() async {
        guard let store else { return }
        if let records = try? await store.records(.places) {
            places = records.map(SavedPlace.parse).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    private func reload() async {
        guard let store else { return }
        loading = true
        defer { loading = false }
        do {
            try await store.refresh(.places)
            await loadLocal()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Search knows the ID before the list of places has been opened on this phone.
struct SavedPlacePage: View {
    let id: String
    let store: RecordStore?
    @State private var place: SavedPlace?
    @State private var problem: String?
    @State private var loading = true

    var body: some View {
        Group {
            if let place {
                PlaceDetailPage(place: place, problem: problem)
            } else if loading {
                ProgressView()
            } else {
                ContentUnavailableView {
                    Label("Place Unavailable", systemImage: "mappin.slash")
                } description: {
                    Text(problem ?? "This place is no longer saved.")
                } actions: {
                    if problem != nil, store != nil {
                        Button("Try Again") { Task { await load() } }
                    }
                }
            }
        }
        .task(id: id) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        guard let store else {
            problem = "This device has no address of the web app."
            return
        }
        place = try? await SavedPlace.cached(id, in: store)
        do {
            try await store.refresh(.places)
            place = try await SavedPlace.cached(id, in: store)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct PlaceDetailPage: View {
    let place: SavedPlace
    var problem: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        SjelGroupPage(hour: TodayClock.hour) {
            if let problem {
                SjelGroup {
                    SjelGroupLine("Saved copy", detail: problem, systemImage: "clock.arrow.circlepath", tint: .orange)
                }
            }
            if let coordinate = place.coordinate {
                let region = MKCoordinateRegion(
                    center: coordinate,
                    span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)
                )
                Map(initialPosition: .region(region)) {
                    Marker(place.name, coordinate: coordinate)
                        .tint(Color.accentColor)
                }
                .frame(height: 220)
                .clipShape(RoundedRectangle(cornerRadius: SjelRadius.tile, style: .continuous))

                Button {
                    let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
                    let item = MKMapItem(location: location, address: nil)
                    item.name = place.name
                    item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
                } label: {
                    Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.sjelProminent)
            }

            if !place.summary.isEmpty || !place.address.isEmpty || !place.locationLine.isEmpty || !place.kind.isEmpty {
                SjelGroup("Details") {
                    if !place.kind.isEmpty {
                        SjelGroupLine("Kind", detail: place.kind.capitalized, systemImage: place.symbol)
                    }
                    if !place.summary.isEmpty {
                        SjelGroupLine(place.summary, systemImage: "text.alignleft")
                    }
                    if !place.locationLine.isEmpty {
                        SjelGroupLine(place.locationLine, systemImage: "globe.europe.africa")
                    }
                    if !place.address.isEmpty {
                        SjelGroupLine(place.address, systemImage: "mappin")
                    }
                }
            }

            if let url = place.url {
                SjelGroup {
                    Button {
                        openURL(url)
                    } label: {
                        SjelGroupRow("Open Website", detail: url.host(), systemImage: "safari")
                    }
                    .buttonStyle(.plain)
                }
            }

            if !place.note.isEmpty {
                SjelGroup("Notes") {
                    Text(place.note)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .navigationTitle(place.name)
        .navigationBarTitleDisplayMode(.large)
    }
}
