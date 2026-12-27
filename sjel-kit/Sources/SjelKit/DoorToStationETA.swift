import CoreLocation
import Foundation
import MapKit

/// When to leave for a booked train, from where the device is now. Apple's MapKit gives the time on the way.
public struct LeaveByAdvice: Sendable, Equatable {
    public let departure: Date
    public let travelMinutes: Int
    public let bufferMinutes: Int
    public let leaveBy: Date

    public init(departure: Date, travelMinutes: Int, bufferMinutes: Int) {
        self.departure = departure
        self.travelMinutes = max(0, travelMinutes)
        self.bufferMinutes = max(0, bufferMinutes)
        self.leaveBy = departure.addingTimeInterval(-Double(self.travelMinutes + self.bufferMinutes) * 60)
    }

    public func headline(now: Date, calendar: Calendar = .current) -> String {
        let minutesLeft = Int((leaveBy.timeIntervalSince(now) / 60).rounded(.up))
        if minutesLeft <= 0 {
            return "Leave now"
        }
        if minutesLeft <= 90 {
            return "Leave in \(MomentComposer.durationText(minutesLeft))"
        }
        return "Leave by \(clock(leaveBy, calendar: calendar))"
    }

    public func detail() -> String {
        "\(travelMinutes) min to station · \(bufferMinutes) min buffer"
    }

    private func clock(_ date: Date, calendar: Calendar) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }
}

extension LeaveByAdvice {
    /// Minutes from one place to the other, to arrive at a time. Nil when nobody knows.
    public typealias Travel = @Sendable (_ from: RoutePoint, _ to: RoutePoint, _ arrival: Date) async -> Int?

    /// Nearer than this, you are at the station.
    static let arrived = 300.0
    /// Up to this distance people walk.
    static let walkable = 1500.0
    /// Farther than this, the device is not where the journey starts.
    static let nearby = 100_000.0

    /// Nil at the station, far away from it, or without a known way.
    public static func make(departure: Date, from here: RoutePoint, to station: RoutePoint, buffer: Int, travel: Travel = mapKit) async -> LeaveByAdvice? {
        guard (arrived...nearby).contains(here.distance(to: station)),
              let minutes = await travel(here, station, departure.addingTimeInterval(-Double(buffer) * 60)) else { return nil }
        return LeaveByAdvice(departure: departure, travelMinutes: minutes, bufferMinutes: buffer)
    }

    /// On foot for a short way, else by public transport.
    public static let mapKit: Travel = { from, to, arrival in
        func item(_ point: RoutePoint) -> MKMapItem { MKMapItem(location: CLLocation(latitude: point.latitude, longitude: point.longitude), address: nil) }
        let request = MKDirections.Request()
        (request.source, request.destination, request.arrivalDate) = (item(from), item(to), arrival)
        request.transportType = from.distance(to: to) <= walkable ? .walking : .transit
        guard let response = try? await MKDirections(request: request).calculateETA() else { return nil }
        return max(1, Int((response.expectedTravelTime / 60).rounded(.up)))
    }
}
