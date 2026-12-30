import Foundation
import SjelKit

extension ExploreEdit {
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
    static func withPeople() async throws -> Self {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            return try await withPeople(server: SampleHomelabServer.address, send: ExploreExample.shared.send)
        }
        #endif
        guard let server = Vault.webApp else { throw HomelabFailure.noAccess }
        return try await withPeople(server: server)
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
