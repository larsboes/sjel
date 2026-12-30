import MapKit
import SwiftUI

/// A route joins consecutive scheduled stops only. Never draw across an unknown stop,
/// or make a place saved for later look like part of the itinerary.
public struct ExplorePins {
    public struct Pin: Identifiable {
        public let id, title, symbol: String
        public let coordinate: CLLocationCoordinate2D
        public let order: Int?
        public let tint: Color
    }

    public private(set) var markers: [Pin] = []
    public private(set) var segments: [[CLLocationCoordinate2D]] = []

    public init(copy: ExploreSnapshot, results: [ExploreSnapshot.Node], path: [String], day: String? = nil) {
        var seen = Set<String>()
        func add(_ node: ExploreSnapshot.Node?, order: Int? = nil, context: String? = nil) {
            guard let node, let coordinate = node.coordinate, seen.insert(node.id).inserted else { return }
            let prefix = node.isApproximate ? "Approx. " : (context.map { $0 + " · " } ?? "")
            markers.append(Pin(id: node.id, title: prefix + node.label, symbol: node.symbol, coordinate: coordinate, order: order, tint: node.tint))
        }
        guard let id = path.last, let record = copy.nodes[id] else {
            for node in results { add(node) }
            return
        }
        let linked = copy.connections(id)
        let trip: String?
        switch record.kind {
        case "trip": trip = id
        case "place": trip = path.dropLast().last.flatMap { copy.nodes[$0]?.kind == "trip" ? $0 : nil }
        case "film":
            let trips = linked.filter { $0.inferred != true && $0.relation == "film" && copy.nodes[$0.other(id)]?.kind == "trip" }
            trip = trips.count == 1 ? trips.first?.other(id) : nil
        default: trip = nil
        }
        if let trip {
            var last: CLLocationCoordinate2D?
            for stop in copy.stops(trip) where day == nil || stop.day == day {
                let place = copy.nodes[stop.to]
                add(place, order: stop.order)
                let point = place?.coordinate
                if let last, let point { segments.append([last, point]) }
                last = point
            }
        }
        add(record)
        for link in linked where day == nil {
            if record.kind == "person", link.relation != "meeting" { continue }
            if link.context {
                add(copy.nodes[link.other(id)], context: link.label)
            } else if link.relation != "alternative", link.inferred != true {
                add(copy.nodes[link.other(id)])
            }
            if link.relation == "film", link.inferred != true, record.kind == "trip" {
                for area in copy.connections(link.from) where area.relation == "footage" || area.relation == "mapArea" {
                    add(copy.nodes[area.other(link.from)])
                }
            }
        }
    }
}

/// Pins that would cover each other at one zoom, as one circle with a number.
public struct ExploreClusters {
    public struct Cluster: Identifiable {
        public let pins: [ExplorePins.Pin]
        /// The pin nearest to the middle, so the circle stands on a real place.
        public var id: String { "cluster:" + pins[0].id }
        public var region: MKCoordinateRegion {
            let lat = pins.map(\.coordinate.latitude), lon = pins.map(\.coordinate.longitude)
            return MKCoordinateRegion(center: .init(latitude: (lat.min()! + lat.max()!) / 2, longitude: (lon.min()! + lon.max()!) / 2),
                                      span: .init(latitudeDelta: max(0.02, (lat.max()! - lat.min()!) * 1.6), longitudeDelta: max(0.02, (lon.max()! - lon.min()!) * 1.6)))
        }
    }
    public private(set) var single: [ExplorePins.Pin] = []
    public private(set) var groups: [Cluster] = []

    /// - Parameter cell: the side of one square in degrees. Nil keeps every pin.
    public init(_ pins: [ExplorePins.Pin], cell: Double?) {
        guard let cell, cell > 0 else {
            single = pins
            return
        }
        var squares: [SIMD2<Int>: [ExplorePins.Pin]] = [:]
        var order: [SIMD2<Int>] = []
        for pin in pins {
            let key = SIMD2(Int((pin.coordinate.latitude / cell).rounded(.down)), Int((pin.coordinate.longitude / cell).rounded(.down)))
            if squares[key] == nil { order.append(key) }
            squares[key, default: []].append(pin)
        }
        for key in order {
            // Two pins still read well. A number helps from three.
            if let pins = squares[key] { if pins.count < 3 { single += pins } else { groups.append(Cluster(pins: pins)) } }
        }
    }
}

public struct ExploreMap: View {
    let copy: ExploreSnapshot
    let results: [ExploreSnapshot.Node]
    let path: [String]
    let day: String?
    let here: CLLocationCoordinate2D?
    @Binding var position: MapCameraPosition
    let choose: (String) -> Void
    @State private var cell: Double?

    public init(copy: ExploreSnapshot, results: [ExploreSnapshot.Node], path: [String], day: String? = nil, here: CLLocationCoordinate2D? = nil,
                position: Binding<MapCameraPosition>, choose: @escaping (String) -> Void) {
        (self.copy, self.results, self.path, self.day, self.here, _position, self.choose) = (copy, results, path, day, here, position, choose)
    }

    public var body: some View {
        let pins = ExplorePins(copy: copy, results: results, path: path, day: day)
        // A chosen record shows each of its pins.
        let clusters = ExploreClusters(pins.markers, cell: path.isEmpty ? cell : nil)
        let selection = Binding<String?>(get: { path.last }, set: { id in
            guard let id else { return }
            if let group = clusters.groups.first(where: { $0.id == id }) {
                withAnimation(.smooth) { position = .region(group.region) }
            } else { choose(id) }
        })
        if pins.markers.isEmpty && here == nil {
            ContentUnavailableView("No Mapped Places", systemImage: "mappin.slash")
                .background(.regularMaterial)
        } else {
            Map(position: $position, selection: selection) {
                ForEach(Array(pins.segments.enumerated()), id: \.offset) { _, points in
                    MapPolyline(coordinates: points)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [4, 6]))
                }
                ForEach(clusters.single) { pin in
                    if let order = pin.order {
                        Marker(pin.title, monogram: Text(String(order)), coordinate: pin.coordinate)
                            .tint(Color.accentColor).tag(pin.id)
                    } else {
                        Marker(pin.title, systemImage: pin.symbol, coordinate: pin.coordinate)
                            .tint(pins.segments.isEmpty ? pin.tint : .secondary).tag(pin.id)
                    }
                }
                ForEach(clusters.groups) { group in
                    Annotation("", coordinate: group.pins[0].coordinate) {
                        Text(group.pins.count, format: .number)
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                            .frame(minWidth: 40, minHeight: 40)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .accessibilityLabel("\(group.pins.count) records")
                            .accessibilityHint("Zooms in")
                    }
                    .tag(group.id)
                }
                if let here { Marker("My Location", systemImage: "location.fill", coordinate: here).tint(.blue) }
            }
            .mapControls { MapCompass(); MapScaleView() }
            .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
            .onMapCameraChange(frequency: .onEnd) { context in
                // About one pin in width. A power of two keeps the groups while the map moves.
                cell = exp2(log2(max(context.region.span.longitudeDelta, 0.0001) / 9).rounded())
            }
        }
    }
}
