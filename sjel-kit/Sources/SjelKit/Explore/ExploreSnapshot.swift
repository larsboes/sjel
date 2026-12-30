import CoreLocation
import Foundation

/// The travel part of the homelab graph. Both map pins and list rows use the same IDs.
public struct ExploreSnapshot: HomelabAnswer {
    public static let path = "api/explore"
    /// The same graph with people. No app keeps a copy of it.
    public static let peoplePath = "api/records/people/explore"
    public static let fileName = "explore.json"

    public struct Node: Codable, Identifiable, Sendable {
        public let id, kind, label, detail: String
        public let lat, lon: Double?
        /// For an event the status is the verdict. For a person it says if I can stay there.
        public let start, end, status: String?

        public var recordID: String { String(id.dropFirst(kind.count + 1)) }

        public var coordinate: CLLocationCoordinate2D? {
            guard ["place", "event", "person"].contains(kind) || isApproximate, let lat, let lon else { return nil }
            let point = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            return CLLocationCoordinate2DIsValid(point) ? point : nil
        }

        public var isApproximate: Bool { kind == "footage" || kind == "destination" }

        public var symbol: String {
            switch kind {
            case "trip": "suitcase"
            case "film": "film"
            case "footage": "video"
            case "destination": "circle.dashed"
            case "person": status == "yes" || status == "ask" ? "bed.double" : "person"
            case "event": "ticket"
            default: coordinate == nil ? "mappin.slash" : "mappin.and.ellipse"
            }
        }

        public var subtitle: String {
            let text = detail.isEmpty ? kind.capitalized : detail
            if kind == "place", coordinate == nil { return "\(text) · No position" }
            return text
        }

        public var years: [Int] {
            guard ["trip", "film", "event"].contains(kind), let start, let first = Int(start.prefix(4)) else { return [] }
            let last = end.flatMap { Int($0.prefix(4)) } ?? first
            return last > first ? Array(first...last) : [first]
        }
    }

    /// `May 4, 2025` for `2025-05-04`. Text that is not a day stays as it is.
    public static func label(day: String) -> String { PlanDate.day(day).map { PlanDate.label($0, now: .now) } ?? day }

    public struct Link: Codable, Sendable {
        public let from, to, relation, label: String
        public let day: String?
        public let order: Int?
        public let inferred: Bool?
        public let source: String?

        /// The day as the owner reads it.
        public var when: String? { day.map(ExploreSnapshot.label) }

        /// These links provide context only. They never supply day or stop numbers.
        public var context: Bool { ["destination", "near", "mentions", "savedPlace", "mapArea", "nearCity", "footage"].contains(relation) }
        public var provenance: String? {
            guard let source, source != "Record", !source.isEmpty else { return nil }
            return source
        }

        public func other(_ id: String) -> String { id == from ? to : from }
    }

    private struct Answer: Codable {
        let schema: Int
        let saved_at: Double
        let nodes: [Node]
        let links: [Link]
        var edits: [ExploreEdit]?
        var suggestions: [ExploreSuggestion]?
    }

    public let savedAt: Date
    public let nodes: [String: Node]
    public let years: [Int]
    private let links: [String: [Link]]
    /// Revisions and suggestions belong only to a successful online read.
    public let edits: [ExploreEdit]?
    public let suggestions: [ExploreSuggestion]

    /// SavedAnswer calls this before replacing the offline file. Reject an accidental
    /// private answer even when only the link to a person is left.
    public static func read(_ data: Data, askedAt: Date?) throws(HomelabFailure) -> Self {
        try decode(data, people: false, online: askedAt != nil)
    }

    public static func decode(_ data: Data, people: Bool, online: Bool = false) throws(HomelabFailure) -> Self {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data), answer.schema == 1 else { throw .unsupported }
        if !people {
            guard !answer.nodes.contains(where: { $0.kind == "person" || $0.id.hasPrefix("person:") }),
                  !answer.links.contains(where: { $0.from.hasPrefix("person:") || $0.to.hasPrefix("person:") }) else { throw .unsupported }
        }
        let travel = answer.nodes.filter { ["trip", "place", "film", "footage", "destination", "event", "person"].contains($0.kind) }
        var records = [String: Node]()
        for node in travel {
            guard node.id.hasPrefix(node.kind + ":"), !node.recordID.isEmpty, records[node.id] == nil else { throw .unsupported }
            records[node.id] = node
        }
        var links = [String: [Link]]()
        for link in answer.links where records[link.from] != nil && records[link.to] != nil {
            links[link.from, default: []].append(link)
            links[link.to, default: []].append(link)
        }
        let edits = online && !people ? answer.edits?.filter {
            $0.isAllowed(in: records)
        } : nil
        let suggestions = edits == nil ? [] : (answer.suggestions ?? []).filter { candidate in
            candidate.relation == "film" && records[candidate.from]?.kind == "film" &&
                ["trip", "place"].contains(records[candidate.to]?.kind ?? "") &&
                edits?.contains { $0.from == candidate.from && $0.to == candidate.to && $0.active } == false
        }
        return Self(savedAt: Date(timeIntervalSince1970: answer.saved_at / 1000), nodes: records,
                    years: Set(travel.flatMap(\.years)).sorted(by: >), links: links, edits: edits, suggestions: suggestions)
    }

    /// Persist only the travel fields used here. The graph also carries unrelated
    /// records, link edits and server metadata that do not belong in this copy.
    public func kept(over saved: Self?, data: Data) throws -> (answer: Self, file: Data) {
        guard !nodes.values.contains(where: { $0.kind == "person" }) else { throw HomelabFailure.unsupported }
        let outgoing = links.flatMap { id, edges in edges.filter { $0.from == id } }
        let answer = Answer(schema: 1, saved_at: savedAt.timeIntervalSince1970 * 1000, nodes: Array(nodes.values), links: outgoing)
        return (self, try JSONEncoder().encode(answer))
    }

    public func connections(_ id: String) -> [Link] {
        (links[id] ?? []).sorted { ($0.order ?? Int.max) < ($1.order ?? Int.max) }
    }

    /// The same place can occur several times. Preserve every visit, including missing positions.
    public func stops(_ trip: String) -> [Link] { connections(trip).filter { $0.relation == "stop" && $0.from == trip } }

    /// A year restricts the map to trips and films in that year and their own links.
    /// Two trips sharing a place do not pull one another into the result.
    public func results(year: Int?, search: String) -> [Node] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        var allowed = Set<String>()
        if let year {
            for dated in nodes.values where dated.years.contains(year) {
                allowed.insert(dated.id)
                for link in links[dated.id] ?? [] {
                    let id = link.other(dated.id)
                    if nodes[id]?.kind != "trip" { allowed.insert(id) }
                }
            }
        }
        return nodes.values.filter { node in
            (year == nil || allowed.contains(node.id)) &&
                (query.isEmpty || node.label.localizedStandardContains(query) || node.detail.localizedStandardContains(query))
        }.sorted { lhs, rhs in
            if lhs.start != rhs.start { return (lhs.start ?? "") > (rhs.start ?? "") }
            return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
        }
    }

    /// The graph with people. It bypasses `SavedAnswer`, so no file ever holds them. A cancelled request never reaches the screen.
    public static func withPeople(server: URL, send: RecordStore.Send = request) async throws -> Self {
        let (data, response) = try await send(URLRequest(url: server.appending(path: peoplePath)))
        guard let http = response as? HTTPURLResponse else { throw HomelabFailure.unreachable }
        if http.statusCode == 403 { throw HomelabFailure.noAccess }
        guard http.statusCode == 200 else { throw HomelabFailure.unreachable }
        return try decode(data, people: true)
    }

    @Sendable public static func request(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await session.data(for: request)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

#if DEBUG
extension ExploreSnapshot {
    public static func sample(people: Bool = false, at date: Date = .now) -> Data {
        let person = people ? #",{"id":"person:guest","kind":"person","label":"Avery","detail":"Trip companion"}"# : ""
        let link = people ? #",{"from":"trip:coast","to":"person:guest","relation":"companion","label":"Travelled with"}"# : ""
        return Data("""
        {"schema":1,"saved_at":\(Int(date.timeIntervalSince1970 * 1000)),"nodes":[
            {"id":"trip:coast","kind":"trip","label":"Salt Coast","detail":"May 2025","start":"2025-05-04","end":"2025-05-06"},
            {"id":"destination:region","kind":"destination","label":"Salt Bay","detail":"Approximate region","lat":40.01,"lon":-8.5},
            {"id":"trip:winter","kind":"trip","label":"Winter light","detail":"December 2023","start":"2023-12-30","end":"2024-01-02"},
            {"id":"place:pier","kind":"place","label":"Salt Pier","detail":"Harbour","lat":41.15,"lon":-8.61},
            {"id":"place:cafe","kind":"place","label":"Lighthouse Café","detail":"Old town","lat":38.72,"lon":-9.14},
            {"id":"place:hill","kind":"place","label":"Green Hill","detail":"Viewpoint","lat":37.1,"lon":-8.67},
            {"id":"place:museum","kind":"place","label":"Rail Museum","detail":"Museum"},
            {"id":"footage:bay","kind":"footage","label":"Bay area","detail":"Approximate filming area","lat":38.8,"lon":-8.8},
            {"id":"event:tide","kind":"event","label":"Tide & Salt","detail":"Not judged · Pier Hall","lat":38.9,"lon":-7.9,"start":"2099-06-01"},
            {"id":"event:run","kind":"event","label":"Harbour run","detail":"Going","status":"go","lat":39.7,"lon":-7.8,"start":"2099-05-20"},
            {"id":"film:tide","kind":"film","label":"After the tide","detail":"Finished film","status":"Delivered","start":"2025-05"}\(person)
        ],"links":[
            {"from":"trip:coast","to":"place:cafe","relation":"stop","label":"Stop 2","order":2,"day":"2025-05-05"},
            {"from":"trip:coast","to":"place:pier","relation":"stop","label":"Stop 1","order":1,"day":"2025-05-04"},
            {"from":"trip:coast","to":"place:hill","relation":"stop","label":"Stop 3","order":3,"day":"2025-05-06"},
            {"from":"trip:winter","to":"destination:region","relation":"destination","inferred":true,"source":"Trip title","label":"Approximate destination"},
            {"from":"trip:winter","to":"place:cafe","relation":"stop","label":"Stop 1","order":1},
            {"from":"trip:winter","to":"place:museum","relation":"alternative","label":"Alternative"},
            {"from":"film:tide","to":"footage:bay","relation":"footage","label":"Filming area"},
            {"from":"footage:bay","to":"destination:region","relation":"nearCity","inferred":true,"source":"Film plan","label":"Nearby city"},
            {"from":"film:tide","to":"trip:coast","relation":"film","label":"Film of trip"}\(link)
        ],"edits":[{"from":"film:tide","to":"trip:coast","relation":"film","revision":4,"active":true}],
        "suggestions":[{"from":"film:tide","to":"place:pier","relation":"film","reason":"Footage near the pier"}]}
        """.utf8)
    }
}
#endif
