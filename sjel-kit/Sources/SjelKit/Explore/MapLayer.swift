import Foundation
import SwiftUI

/// What the map can show or hide.
public enum MapLayer: String, CaseIterable, Identifiable, Sendable {
    case places, trips, films, events, people

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public var symbol: String {
        switch self {
        case .places: "mappin"
        case .trips: "suitcase"
        case .films: "film"
        case .events: "ticket"
        case .people: "person.2"
        }
    }

    public init?(kind: String) {
        switch kind {
        case "place": self = .places
        case "trip", "destination": self = .trips
        case "film", "footage": self = .films
        case "event": self = .events
        case "person": self = .people
        default: return nil
        }
    }

    /// People stay off until the owner asks for them, because their answer is private and needs the homelab.
    public static let standard: Set<MapLayer> = [.places, .trips, .films, .events]
}

extension ExploreSnapshot.Node {
    public var layer: MapLayer? { MapLayer(kind: kind) }
    /// I can stay there, or I can ask.
    public var canHost: Bool { kind == "person" && (status == "yes" || status == "ask") }

    /// The colour says the state: a yes, an open question or no state.
    public var tint: Color {
        switch (kind, status) {
        case ("event", "go"), ("person", "yes"): .green
        case ("event", "maybe"), ("person", "ask"): .orange
        default: .accentColor
        }
    }

    /// An event that is over or that I said no to is not a plan any more.
    public func isPlanned(on day: String) -> Bool { kind != "event" || (status != "not" && (end ?? start ?? "9999") >= day) }
}

extension ExploreSnapshot {
    /// The rows and the pins of the overview.
    /// - Parameter year: with a year, events of that year show although they are over.
    public func results(year: Int?, search: String, layers: Set<MapLayer>, onlyHosts: Bool = false, now: Date = .now) -> [Node] {
        let today = PlanDate.text(day: now)
        return results(year: year, search: search).filter { node in
            guard let layer = node.layer, layers.contains(layer) else { return false }
            return (year != nil || node.isPlanned(on: today)) && (!onlyHosts || node.kind != "person" || node.canHost)
        }
    }
}

/// One row of chips over the map. People ask the homelab first, so their chip can show progress.
public struct MapLayerBar: View {
    @Binding var layers: Set<MapLayer>
    @Binding var onlyHosts: Bool
    let isLoadingPeople: Bool

    public init(layers: Binding<Set<MapLayer>>, onlyHosts: Binding<Bool>, isLoadingPeople: Bool = false) {
        (_layers, _onlyHosts, self.isLoadingPeople) = (layers, onlyHosts, isLoadingPeople)
    }

    public var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: SjelSpacing.s) {
                ForEach(MapLayer.allCases) { layer in
                    SjelChip(layer.title, systemImage: layer.symbol, isSelected: layers.contains(layer)) {
                        layers.formSymmetricDifference([layer])
                    }
                    .overlay(alignment: .trailing) { if layer == .people && isLoadingPeople { ProgressView().controlSize(.small).padding(.trailing, SjelSpacing.s) } }
                    .accessibilityIdentifier("sjel.map.layer.\(layer.rawValue)")
                }
                if layers.contains(.people) {
                    SjelChip("Can stay", systemImage: "bed.double", isSelected: onlyHosts) { onlyHosts.toggle() }
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        .accessibilityIdentifier("sjel.map.hosts")
                }
            }
            .animation(.snappy, value: layers)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }
}
