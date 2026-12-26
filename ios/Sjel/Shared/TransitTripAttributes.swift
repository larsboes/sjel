import ActivityKit
import AppIntents
import Foundation

struct TransitTripAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var currentLeg: String
        var nextTransfer: String?
        var transferConfidencePct: Int
        var p90Arrival: Date?
        var delayMin: Int
        var bailoutHint: String?
        var platform: String? = nil
        var platformChanged: Bool = false
        /// Arrival with the live delay. The widget counts down to it.
        var expectedArrival: Date? = nil
        /// Status text from the source, for example "Boarding" for a flight.
        var note: String? = nil
        /// When the live source answered last. Nil without live data.
        var answeredAt: Date? = nil
    }

    var origin: String
    var destination: String
    var legsSummary: String
    /// `LegMode` raw value: "Train" or "Flight". Nil means a train.
    var mode: String? = nil

    var isFlight: Bool { mode == "Flight" }
    var systemImage: String { isFlight ? "airplane" : "tram.fill" }
    var platformLabel: String { isFlight ? "Gate" : "Gl." }
}

/// Interactive Live Activity button intent that dismisses the active transit trip cleanly upon arrival.
struct EndTransitTripActivityIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Arrived — End Trip" }
    static var description: IntentDescription {
        IntentDescription("Ends the active Sjel Transit Live Activity once you have arrived.")
    }

    init() {}

    func perform() async throws -> some IntentResult {
        for activity in Activity<TransitTripAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        return .result()
    }
}
