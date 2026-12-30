import Foundation

public struct ExploreSuggestion: Codable, Sendable {
    public let from, to, relation, reason: String
}

public struct ExploreEdit: Codable, Equatable, Sendable {
    public let from, to, relation: String
    public let revision: Int
    public let active: Bool

    public init(from: String, to: String, relation: String, revision: Int, active: Bool) {
        (self.from, self.to, self.relation, self.revision, self.active) = (from, to, relation, revision, active)
    }

    func isAllowed(in records: [String: ExploreSnapshot.Node]) -> Bool {
        guard let source = records[from], let target = records[to], revision >= 0 else { return false }
        switch (source.kind, target.kind) {
        case ("film", "trip"), ("film", "place"): return relation == "film"
        case ("trip", "place"): return relation == "savedPlace"
        default: return false
        }
    }

    public func reversed(at revision: Int) -> Self {
        Self(from: from, to: to, relation: relation, revision: revision, active: !active)
    }

    public enum Failure: LocalizedError {
        case changed, rejected, unknown
        public var errorDescription: String? {
            switch self {
            case .changed: "This link changed elsewhere. Check the latest list."
            case .rejected: "The server declined this change. Check the latest list."
            case .unknown: "Couldn’t confirm the change. Check the latest list before trying again."
            }
        }
    }

    /// The returned revision belongs to this write. A subsequent read might already
    /// contain someone else's change, which Undo must never overwrite.
    public func send(server: URL, transport: RecordStore.Send) async throws -> Self {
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
}

extension ExploreSnapshot {
    /// Canonical direction matches the web API regardless of which end opened the editor.
    public func edit(_ a: Node, _ b: Node) -> ExploreEdit? {
        guard let edits else { return nil }
        let (first, last) = a.kind == "film" || b.kind == "place" ? (a, b) : (b, a)
        let relation = first.kind == "film" ? "film" : "savedPlace"
        let old = edits.first { $0.from == first.id && $0.to == last.id && $0.relation == relation }
        let change = ExploreEdit(from: first.id, to: last.id, relation: relation, revision: old?.revision ?? 0, active: old?.active != true)
        return change.isAllowed(in: nodes) ? change : nil
    }

    public func canSend(_ change: ExploreEdit) -> Bool {
        guard let a = nodes[change.from], let b = nodes[change.to], !isOld() else { return false }
        return edit(a, b) == change
    }
}
