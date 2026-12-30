import Foundation
import SjelKit

struct ExploreSuggestion: Codable, Sendable {
    let from, to, relation, reason: String
}

struct ExploreEdit: Codable, Equatable, Sendable {
    let from, to, relation: String
    let revision: Int
    let active: Bool

    func isAllowed(in records: [String: ExploreSnapshot.Node]) -> Bool {
        guard let source = records[from], let target = records[to], revision >= 0 else { return false }
        switch (source.kind, target.kind) {
        case ("film", "trip"), ("film", "place"): return relation == "film"
        case ("trip", "place"): return relation == "savedPlace"
        default: return false
        }
    }

    func reversed(at revision: Int) -> Self {
        Self(from: from, to: to, relation: relation, revision: revision, active: !active)
    }

    enum Failure: LocalizedError {
        case changed, rejected, unknown
        var errorDescription: String? {
            switch self {
            case .changed: "This link changed elsewhere. Check the latest list."
            case .rejected: "The server declined this change. Check the latest list."
            case .unknown: "Couldn’t confirm the change. Check the latest list before trying again."
            }
        }
    }

    /// The returned revision belongs to this write. A subsequent read might already
    /// contain someone else's change, which Undo must never overwrite.
    func send(server: URL, transport: RecordStore.Send) async throws -> Self {
        var request = URLRequest(url: server.appending(path: ExploreSnapshot.path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Sjel")
        request.httpBody = try JSONEncoder().encode(self)
        guard let (data, response) = try? await transport(request),
              let http = response as? HTTPURLResponse else { throw Failure.unknown }
        struct Receipt: Decodable { let revision: Int }
        switch http.statusCode {
        case 200:
            guard let result = try? JSONDecoder().decode(Receipt.self, from: data),
                  result.revision > revision else { throw Failure.unknown }
            return reversed(at: result.revision)
        case 403: throw HomelabFailure.noAccess
        case 409: throw Failure.changed
        case 400...499: throw Failure.rejected
        default: throw Failure.unknown
        }
    }

    func save() async throws -> Self {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            return try await send(server: SampleHomelabServer.address, transport: ExploreExample.shared.send)
        }
        #endif
        guard let server = Vault.webApp else { throw HomelabFailure.noAccess }
        return try await send(server: server, transport: ExploreSnapshot.request)
    }
}

extension ExploreSnapshot {
    /// Canonical direction matches the web API regardless of which end opened the editor.
    func edit(_ a: Node, _ b: Node) -> ExploreEdit? {
        guard let edits else { return nil }
        let (first, last) = a.kind == "film" || b.kind == "place" ? (a, b) : (b, a)
        let relation = first.kind == "film" ? "film" : "savedPlace"
        let old = edits.first { $0.from == first.id && $0.to == last.id && $0.relation == relation }
        let change = ExploreEdit(from: first.id, to: last.id, relation: relation, revision: old?.revision ?? 0, active: old?.active != true)
        return change.isAllowed(in: nodes) ? change : nil
    }

    func canSend(_ change: ExploreEdit) -> Bool {
        guard let a = nodes[change.from], let b = nodes[change.to], !isOld() else { return false }
        return edit(a, b) == change
    }
}

#if DEBUG
/// A test run reads its own writes on the next GET. Never touch the real graph or disk.
actor ExploreExample {
    static let shared = ExploreExample()
    private var edits = [ExploreEdit]()
    private var revision = 4

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard TodayFixture.current != .offline, let url = request.url else { throw URLError(.notConnectedToInternet) }
        func reply(_ value: Any, status: Int = 200) throws -> (Data, URLResponse) {
            (try JSONSerialization.data(withJSONObject: value), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        if request.httpMethod == "POST", let body = request.httpBody {
            let change = try JSONDecoder().decode(ExploreEdit.self, from: body)
            let previous = edits.last { $0.from == change.from && $0.to == change.to }
            let expected = previous?.revision ?? (change.to == "trip:coast" ? 4 : 0)
            if expected != change.revision { return try reply(["error": "Changed"], status: 409) }
            revision += 1
            edits.removeAll { $0.from == change.from && $0.to == change.to }
            edits.append(ExploreEdit(from: change.from, to: change.to, relation: change.relation, revision: revision, active: change.active))
            return try reply(["revision": revision])
        }
        return try reply(graph(people: url.path().contains("/people/")))
    }

    private func graph(people: Bool) throws -> [String: Any] {
        let data = ExploreSnapshot.sample(people: people)
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        for field in ["edits", "links"] {
            var rows = object[field] as! [[String: Any]]
            for edit in edits {
                rows.removeAll { $0["from"] as? String == edit.from && $0["to"] as? String == edit.to && $0["relation"] as? String == edit.relation }
                if field == "edits" {
                    rows.append(try JSONSerialization.jsonObject(with: JSONEncoder().encode(edit)) as! [String: Any])
                } else if edit.active {
                    rows.append(["from": edit.from, "to": edit.to, "relation": edit.relation, "label": "Confirmed link"])
                }
            }
            object[field] = rows
        }
        return object
    }
}
#endif
