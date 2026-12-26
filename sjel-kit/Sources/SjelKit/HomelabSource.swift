import Foundation

/// One of the files that an answer of the web app is made of.
public struct HomelabSource: Decodable, Equatable, Sendable, Identifiable {
    public enum State: String, Sendable { case ok, old, missing, unreadable }
    /// `stack`, `stars`, `decisions` or `tasks`.
    public let name, label: String
    /// When the answer was made. A state from a newer web app says nothing about the data, so it never counts as good.
    public let state: State
    /// When it was measured. Nil when nobody knows.
    public let at: Date?
    public var id: String { name }

    enum CodingKeys: CodingKey { case name, label, state, at }
    public init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        name = try box.decode(String.self, forKey: .name)
        label = try box.decode(String.self, forKey: .label)
        state = State(rawValue: try box.decode(String.self, forKey: .state)) ?? .unreadable
        at = try box.decodeIfPresent(Date.self, forKey: .at)
    }
}

/// A known problem in one version of a package.
public struct HomelabFinding: Decodable, Equatable, Sendable {
    /// The project, or a target of the scan such as `brew/delta`.
    public let place: String
    public let package, version, severity, vuln: String
    public let fixedIn: [String]
    /// A web address, or empty.
    public let url: String
    public let urgent: Bool
    enum CodingKeys: String, CodingKey { case place, package, version, severity, vuln, fixedIn = "fixed_in", url, urgent }

    /// 0 is the worst.
    var rank: Int { urgent ? 0 : 1 + (["critical", "high", "medium", "low"].firstIndex(of: severity) ?? 4) }
}
