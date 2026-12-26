#if DEBUG
import Foundation
import Synchronization

/// A stand-in for the web app's offline trip in tests, with one invented trip around the current time.
public final class SampleTripServer: Sendable {
    public enum Line: Sendable { case answers(status: Int, Data), down }
    private let state: Mutex<(line: Line, requests: Int)>

    public init(_ line: Line) { state = Mutex((line, 0)) }
    public func set(_ line: Line) { state.withLock { $0.line = line } }
    public var requests: Int { state.withLock { $0.requests } }

    @Sendable public func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try state.withLock { state in
            state.requests += 1
            guard case .answers(let status, let data) = state.line else { throw URLError(.notConnectedToInternet) }
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    public func store(folder: URL = .temporaryDirectory.appending(path: "trips-\(UUID().uuidString)")) -> SavedAnswer<TripCopy> {
        SavedAnswer(server: URL(string: "https://sjel.example")!, folder: folder, send: send)
    }

    /// Four days on an invented coast, in Lisbon's time zone. The first day is `startsIn` days from today.
    /// On the second day a train leaves 50 minutes after `now`, when `now` is on that day. The ferry on the third day has no time.
    public static func trip(now: Date = .now, savedAt: Date? = nil, startsIn: Int = -1) -> Data {
        let zone = TimeZone(identifier: "Europe/Lisbon")!
        func text(_ date: Date, _ format: String) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = zone
            formatter.dateFormat = format
            return formatter.string(from: date)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let dates = (0..<4).map { text(calendar.date(byAdding: .day, value: startsIn + $0, to: now)!, "yyyy-MM-dd") }
        func item(_ id: String, _ kind: String, _ values: [String: Any]) -> [String: Any] {
            ["id": id, "kind": kind, "title": "", "location": "", "destination": "", "notes": "", "booking": "", "end_days": 0].merging(values) { $1 }
        }
        let departs = now.addingTimeInterval(50 * 60), arrives = departs.addingTimeInterval(80 * 60)
        let sameDay = text(departs, "yyyy-MM-dd") == text(now, "yyyy-MM-dd")
        let nextDay = text(departs, "yyyy-MM-dd") != text(arrives, "yyyy-MM-dd")
        let train = item("train", "transport", ["title": "IC 520", "location": "Salt Coast", "destination": "Three Lakes",
                                                "time": sameDay ? text(departs, "HH:mm") : "23:30", "end_time": sameDay ? text(arrives, "HH:mm") : "00:50",
                                                "end_days": sameDay && !nextDay ? 0 : 1, "booking": "DEMO42"])
        let days: [[[String: Any]]] = [
            [item("flight", "transport", ["title": "Flight ZZ 101", "location": "Example City", "destination": "Salt Coast", "time": "10:35",
                                          "end_time": "12:50", "timezone": "Europe/Berlin", "end_timezone": "Europe/Lisbon"]),
             item("hotel", "stay", ["place_id": "p-hotel", "time": "15:00", "end_time": "11:00", "end_days": 3]),
             item("walk", "activity", ["place_id": "p-walls"])],
            [item("market", "activity", ["place_id": "p-market", "time": "09:30", "end_time": "10:45"]),
             item("lunch", "activity", ["title": "Lunch", "place_id": "p-cafe", "notes": "Ask for the table outside."]), train],
            [item("ferry", "transport", ["title": "Island ferry", "location": "North Pier", "destination": "Gull Island", "minutes": 95]),
             item("cliff", "activity", ["place_id": "p-cliff"]), item("note", "note", ["title": "Bring", "notes": "Rain jacket"])],
            [item("back", "transport", ["title": "Flight ZZ 102", "location": "Salt Coast", "destination": "Example City", "time": "14:20",
                                        "end_time": "18:30", "end_timezone": "Europe/Berlin"])],
        ]
        func place(_ id: String, _ name: String, _ kind: String, _ lat: Double, _ lon: Double) -> (String, [String: Any]) {
            (id, ["id": id, "name": name, "kind": kind, "lat": lat, "lon": lon])
        }
        let places = Dictionary(uniqueKeysWithValues: [
            place("p-hotel", "Harbour Hotel", "hotel", 38.70, -9.14), place("p-walls", "Old Town Walls", "sight", 38.71, -9.13),
            place("p-market", "Fish Market", "market", 38.72, -9.15), place("p-cafe", "Lighthouse Café", "cafe", 38.69, -9.16),
            place("p-cliff", "Cliff Path", "sight", 38.73, -9.20),
        ])
        let titles = ["Arrival", "Old town", "Island", "Home"]
        let plan: [String: Any] = [
            "format": 1, "title": "Salt Coast", "status": "booked", "start": dates[0], "end": dates[3], "timezone": zone.identifier, "notes": "",
            "days": days.enumerated().map { ["id": "d\($0)", "date": dates[$0], "title": titles[$0], "notes": "", "items": $1] as [String: Any] },
        ]
        func line(_ id: String, _ name: String, _ bag: String?, count: Int = 1, packed: Bool = false) -> (line: [String: Any], gear: (String, [String: Any])?) {
            (["id": id, "item_id": bag == nil ? NSNull() : "i-\(id)", "name": name, "count": count, "packed": packed],
             bag.map { ("i-\(id)", ["id": "i-\(id)", "name": name, "bag": $0]) })
        }
        let packing = [line("shoes", "Walking Shoes", "wearing", packed: true), line("charger", "Travel Charger", "carry-on", packed: true),
                       line("camera", "Small Camera", "carry-on"), line("socks", "Merino Socks", "main", count: 4), line("jacket", "Rain Jacket", "main", packed: true),
                       line("gift", "Something for the hosts", nil)]
        let answer: [String: Any] = [
            "schema": 1, "saved_at": Int((savedAt ?? now).timeIntervalSince1970 * 1000),
            "trip": ["id": "00000000-0000-4000-8000-0000000000aa", "revision": 3, "plan": plan, "places": places, "loose": [String](),
                     "packing": packing.map(\.line), "gear": Dictionary(uniqueKeysWithValues: packing.compactMap(\.gear))] as [String: Any],
        ]
        return try! JSONSerialization.data(withJSONObject: answer)
    }
}
#endif
