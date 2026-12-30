import CoreLocation
import Foundation
import SjelKit

/// The travel part of the homelab graph. Both map pins and list rows use the same IDs.
struct ExploreSnapshot: HomelabAnswer {
    static let path = "api/explore"
    static let fileName = "explore.json"

    struct Node: Codable, Identifiable, Sendable {
        let id, kind, label, detail: String
        let lat, lon: Double?
        let start, end, status: String?

        var recordID: String { String(id.dropFirst(kind.count + 1)) }

        var coordinate: CLLocationCoordinate2D? {
            guard kind == "place" || kind == "footage", let lat, let lon else { return nil }
            let point = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            return CLLocationCoordinate2DIsValid(point) ? point : nil
        }

        var symbol: String {
            switch kind {
            case "trip": "suitcase"
            case "film": "film"
            case "footage": "video"
            case "person": "person"
            default: coordinate == nil ? "mappin.slash" : "mappin.and.ellipse"
            }
        }

        var subtitle: String {
            let text = detail.isEmpty ? kind.capitalized : detail
            if kind == "place", coordinate == nil { return "\(text) · No position" }
            return text
        }

        var years: [Int] {
            guard kind == "trip" || kind == "film", let start, let first = Int(start.prefix(4)) else { return [] }
            let last = end.flatMap { Int($0.prefix(4)) } ?? first
            return last > first ? Array(first...last) : [first]
        }
    }

    struct Link: Codable, Sendable {
        let from, to, relation, label: String
        let day: String?
        let order: Int?
        let inferred: Bool?

        func other(_ id: String) -> String { id == from ? to : from }
    }

    private struct Answer: Codable {
        let schema: Int
        let saved_at: Double
        let nodes: [Node]
        let links: [Link]
    }

    let savedAt: Date
    let nodes: [String: Node]
    let years: [Int]
    private let links: [String: [Link]]

    /// SavedAnswer calls this before replacing the offline file. Reject an accidental
    /// private answer even when only the link to a person is left.
    static func read(_ data: Data, askedAt: Date?) throws(HomelabFailure) -> Self {
        try decode(data, people: false)
    }

    static func decode(_ data: Data, people: Bool) throws(HomelabFailure) -> Self {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data), answer.schema == 1 else { throw .unsupported }
        if !people {
            guard !answer.nodes.contains(where: { $0.kind == "person" || $0.id.hasPrefix("person:") }),
                  !answer.links.contains(where: { $0.from.hasPrefix("person:") || $0.to.hasPrefix("person:") }) else { throw .unsupported }
        }
        let travel = answer.nodes.filter { ["trip", "place", "film", "footage", "person"].contains($0.kind) }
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
        return Self(savedAt: Date(timeIntervalSince1970: answer.saved_at / 1000), nodes: records,
                    years: Set(travel.flatMap(\.years)).sorted(by: >), links: links)
    }

    /// Persist only the travel fields used here. The graph also carries unrelated
    /// records, link edits and server metadata that do not belong in this copy.
    func kept(over saved: Self?, data: Data) throws -> (answer: Self, file: Data) {
        guard !nodes.values.contains(where: { $0.kind == "person" }) else { throw HomelabFailure.unsupported }
        let outgoing = links.flatMap { id, edges in edges.filter { $0.from == id } }
        let answer = Answer(schema: 1, saved_at: savedAt.timeIntervalSince1970 * 1000, nodes: Array(nodes.values), links: outgoing)
        return (self, try JSONEncoder().encode(answer))
    }

    func connections(_ id: String) -> [Link] {
        (links[id] ?? []).sorted { ($0.order ?? Int.max) < ($1.order ?? Int.max) }
    }

    /// The same place can occur several times. Preserve every visit, including missing positions.
    func stops(_ trip: String) -> [Link] { connections(trip).filter { $0.relation == "stop" && $0.from == trip } }

    /// A year restricts the map to trips and films in that year and their own links.
    /// Two trips sharing a place do not pull one another into the result.
    func results(year: Int?, search: String) -> [Node] {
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

    /// The optional layer bypasses SavedAnswer entirely. A cancelled request never reaches the UI.
    static func withPeople() async throws -> Self {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            if TodayFixture.current == .offline { throw HomelabFailure.unreachable }
            return try decode(sample(people: true), people: true)
        }
        #endif
        guard let address = Vault.webApp?.appending(path: "api/records/people/explore") else {
            throw HomelabFailure.noAccess
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: address)
        guard let http = response as? HTTPURLResponse else { throw HomelabFailure.unreachable }
        if http.statusCode == 403 { throw HomelabFailure.noAccess }
        guard http.statusCode == 200 else { throw HomelabFailure.unreachable }
        return try decode(data, people: true)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

#if DEBUG
extension ExploreSnapshot {
    static func sample(people: Bool = false, at date: Date = .now) -> Data {
        let person = people ? #",{"id":"person:guest","kind":"person","label":"Avery","detail":"Trip companion"}"# : ""
        let link = people ? #",{"from":"trip:coast","to":"person:guest","relation":"companion","label":"Travelled with"}"# : ""
        return Data("""
        {"schema":1,"saved_at":\(Int(date.timeIntervalSince1970 * 1000)),"nodes":[
            {"id":"trip:coast","kind":"trip","label":"Salt Coast","detail":"May 2025","start":"2025-05-04","end":"2025-05-06"},
            {"id":"trip:winter","kind":"trip","label":"Winter light","detail":"December 2023","start":"2023-12-30","end":"2024-01-02"},
            {"id":"place:pier","kind":"place","label":"Salt Pier","detail":"Harbour","lat":41.15,"lon":-8.61},
            {"id":"place:cafe","kind":"place","label":"Lighthouse Café","detail":"Old town","lat":38.72,"lon":-9.14},
            {"id":"place:hill","kind":"place","label":"Green Hill","detail":"Viewpoint","lat":37.1,"lon":-8.67},
            {"id":"place:museum","kind":"place","label":"Rail Museum","detail":"Museum"},
            {"id":"footage:bay","kind":"footage","label":"Bay area","detail":"Approximate filming area","lat":38.8,"lon":-8.8},
            {"id":"film:tide","kind":"film","label":"After the tide","detail":"Finished film","status":"Delivered","start":"2025-05"}\(person)
        ],"links":[
            {"from":"trip:coast","to":"place:cafe","relation":"stop","label":"Stop 2","order":2,"day":"2025-05-05"},
            {"from":"trip:coast","to":"place:pier","relation":"stop","label":"Stop 1","order":1,"day":"2025-05-04"},
            {"from":"trip:coast","to":"place:hill","relation":"stop","label":"Stop 3","order":3,"day":"2025-05-06"},
            {"from":"trip:winter","to":"place:cafe","relation":"stop","label":"Stop 1","order":1},
            {"from":"trip:winter","to":"place:museum","relation":"alternative","label":"Alternative"},
            {"from":"film:tide","to":"footage:bay","relation":"footage","label":"Filming area"},
            {"from":"film:tide","to":"trip:coast","relation":"film","label":"Film of trip"}\(link)
        ]}
        """.utf8)
    }
}
#endif
