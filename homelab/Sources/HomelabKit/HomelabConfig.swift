import Foundation

/// The private values of the homelab: the seed node, the laptop's reading and the inventory repository.
/// They come from `~/.config/sjel/apps.json` (example: `ios/Sjel/apps.example.json`), section `homelab`.
/// The Mac reads the file at launch. `deploy.py` puts it into the iPhone app's Info.plist.
public struct HomelabConfig: Sendable, Equatable {
    /// The one node Sjel knows by itself. It lists the others in `nodes.json`.
    public var node: HomelabNode?
    /// The laptop's `mac.json` on the tailnet, for the iPhone. The Mac asks its own local service.
    public var macURL: URL?
    /// The GitHub repository with `nodes.toml`, as `owner/name`.
    public var repository: String?

    /// An app test gets made-up values and never reads the owner's file.
    public static let current = HomelabFixture.isActive ? HomelabFixture.config : HomelabConfig(from: storedFile())

    /// A missing or unreadable file leaves every value nil, and the views say what is not set up.
    init(from data: Data?) {
        struct File: Decodable {
            struct Homelab: Decodable {
                var node: NodeDirectory.Entry?
                var macUrl: URL?
                var repository: String?
            }
            var homelab: Homelab?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let homelab = data.flatMap { try? decoder.decode(File.self, from: $0) }?.homelab
        node = homelab?.node.map { HomelabNode(name: $0.name, statusURL: $0.statusUrl, pushURL: $0.pushUrl) }
        macURL = homelab?.macUrl
        repository = homelab?.repository
    }

    init(node: HomelabNode?, macURL: URL?, repository: String?) {
        self.node = node
        self.macURL = macURL
        self.repository = repository
    }

    #if os(macOS)
    public static let setupHint = "Add it to ~/.config/sjel/apps.json, then open Sjel again."
    private static func storedFile() -> Data? {
        try? Data(contentsOf: URL.homeDirectory.appending(path: ".config/sjel/apps.json"))
    }
    #else
    public static let setupHint = "Add it to ~/.config/sjel/apps.json on the Mac, then install Sjel again."
    private static func storedFile() -> Data? {
        (Bundle.main.object(forInfoDictionaryKey: "SjelConfig") as? String).flatMap { Data(base64Encoded: $0) }
    }
    #endif
}
