import MapKit
import SwiftUI

/// A route joins consecutive scheduled stops only. Never draw across an unknown stop,
/// or make a place saved for later look like part of the itinerary.
struct ExplorePins {
    struct Pin: Identifiable {
        let id, title, symbol: String
        let coordinate: CLLocationCoordinate2D
        let order: Int?
    }

    var markers: [Pin] = []
    var segments: [[CLLocationCoordinate2D]] = []

    init(copy: ExploreSnapshot, results: [ExploreSnapshot.Node], path: [String], day: String? = nil) {
        var seen = Set<String>()
        func add(_ node: ExploreSnapshot.Node?, order: Int? = nil, context: String? = nil) {
            guard let node, let coordinate = node.coordinate, seen.insert(node.id).inserted else { return }
            let prefix = node.isApproximate ? "Approx. " : (context.map { $0 + " · " } ?? "")
            markers.append(Pin(id: node.id, title: prefix + node.label, symbol: node.symbol, coordinate: coordinate, order: order))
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

struct ExploreMap: View {
    let copy: ExploreSnapshot
    let results: [ExploreSnapshot.Node]
    let path: [String]
    let day: String?
    let here: CLLocationCoordinate2D?
    @Binding var position: MapCameraPosition
    let choose: (String) -> Void

    var body: some View {
        let pins = ExplorePins(copy: copy, results: results, path: path, day: day)
        let selection = Binding<String?>(get: { path.last }, set: { if let id = $0 { choose(id) } })
        if pins.markers.isEmpty && here == nil {
            ContentUnavailableView("No Mapped Places", systemImage: "mappin.slash")
                .background(.regularMaterial)
        } else {
            Map(position: $position, selection: selection) {
                ForEach(Array(pins.segments.enumerated()), id: \.offset) { _, points in
                    MapPolyline(coordinates: points)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [4, 6]))
                }
                ForEach(pins.markers) { pin in
                    if let order = pin.order {
                        Marker(pin.title, monogram: Text(String(order)), coordinate: pin.coordinate)
                            .tint(Color.accentColor).tag(pin.id)
                    } else {
                        Marker(pin.title, systemImage: pin.symbol, coordinate: pin.coordinate)
                            .tint(pins.segments.isEmpty ? Color.accentColor : .secondary).tag(pin.id)
                    }
                }
                if let here { Marker("My Location", systemImage: "location.fill", coordinate: here).tint(.blue) }
            }
            .mapControls { MapCompass(); MapScaleView() }
            .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        }
    }
}
