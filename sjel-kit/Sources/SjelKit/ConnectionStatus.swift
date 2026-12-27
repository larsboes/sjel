import Foundation

/// Honest transfer status between two consecutive booked legs.
/// Shows minutes to change and says "maybe" when only departure delay is known—never a false promise.
public struct ConnectionStatus: Sendable, Equatable {
    public enum Verdict: String, Sendable, Equatable {
        case comfortable
        case tight
        case likelyMissed
        case uncertain
    }

    /// A longer wait is no change of trains.
    static let longChange: TimeInterval = 2 * 3600

    public let transferMinutes: Int
    public let arrivalIsConfirmed: Bool
    public let verdict: Verdict
    public let summary: String

    /// Computes transfer status from the first leg's arrival (live destination arrival when known)
    /// and the next leg's departure.
    public static func evaluate(
        firstArrives: Date,
        nextDeparts: Date,
        arrivalIsConfirmed: Bool,
        minimumWalkMinutes: Int = 5
    ) -> ConnectionStatus {
        let minutes = Int((nextDeparts.timeIntervalSince(firstArrives) / 60).rounded(.down))
        let verdict: Verdict
        let summary: String

        if minutes < 0 {
            verdict = arrivalIsConfirmed ? .likelyMissed : .uncertain
            summary = arrivalIsConfirmed
                ? "You will miss the connection (\(abs(minutes)) min short)"
                : "Connection may be missed (destination arrival unconfirmed)"
        } else if !arrivalIsConfirmed {
            verdict = .uncertain
            summary = "Maybe \(minutes) min to change (destination arrival unconfirmed)"
        } else if minutes < minimumWalkMinutes {
            verdict = .tight
            summary = "Tight connection: \(minutes) min to change"
        } else {
            verdict = .comfortable
            summary = "\(minutes) min to change"
        }

        return ConnectionStatus(
            transferMinutes: minutes,
            arrivalIsConfirmed: arrivalIsConfirmed,
            verdict: verdict,
            summary: summary
        )
    }

    /// Expected Zugbindung lift hint following DB rules:
    /// 20 min national / 60 min international at the destination.
    /// Says "maybe" whenever destination arrival is not confirmed.
    public static func zugbindungHint(
        expectedDestinationDelayMin: Int?,
        departureDelayMin: Int,
        isInternational: Bool = false,
        cancelled: Bool = false
    ) -> String? {
        if cancelled { return "Train cancelled — another train is allowed." }
        let threshold = isInternational ? 60 : 20
        if let destDelay = expectedDestinationDelayMin {
            if destDelay >= threshold {
                return "Expected +\(destDelay) min at destination — another train may be allowed."
            }
            return nil
        }
        if departureDelayMin >= threshold {
            return "+\(departureDelayMin) min at departure — another train maybe allowed once destination arrival is confirmed."
        }
        return nil
    }
}

public extension [TripLeg] {
    /// Whether the next train still waits, such as "RE 5: Maybe 8 min to change". Nil without live data, without a change, or when the change is long.
    func connection(after leg: TripLeg, live: BookedLegLiveStatus?) -> ConnectionStatus? {
        guard let first = leg.booked, let live, live.isLive, !live.cancelled, live.code == first.code, let arrives = live.expectedArrival,
              let index = firstIndex(where: { $0.id == leg.id }), let next = self[(index + 1)...].first?.booked, next.mode == .train,
              next.origin.compare(first.destination, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame,
              (0...ConnectionStatus.longChange).contains(next.departs.timeIntervalSince(first.arrives)) else { return nil }
        // For a train, the source gives only the delay at its departure (`RailAPI.status`).
        let status = ConnectionStatus.evaluate(firstArrives: arrives, nextDeparts: next.departs, arrivalIsConfirmed: first.mode == .flight)
        return ConnectionStatus(transferMinutes: status.transferMinutes, arrivalIsConfirmed: status.arrivalIsConfirmed, verdict: status.verdict,
                                summary: "\(next.code): \(status.summary)")
    }
}
