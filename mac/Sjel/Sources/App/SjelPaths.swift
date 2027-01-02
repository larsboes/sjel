import AppKit
import Foundation
import RoomsKit
import SjelKit
#if canImport(PhotoReviewKit)
import PhotoReviewKit
#endif

enum SjelPaths {
    static let repoRoot: URL = {
        if let path = Bundle.main.object(forInfoDictionaryKey: "SjelRepoPath") as? String {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        return URL.homeDirectory.appending(path: "Developer/sjel")
    }()

    /// The `uv` binary for repo tools. A Finder launch has no shell PATH, so look in the install folders.
    static var uv: String? {
        ["/opt/homebrew/bin/uv", "/usr/local/bin/uv", "/usr/bin/uv"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The private agent settings and notes, checked out next to Sjel.
    static let privateRoot = repoRoot.deletingLastPathComponent().appending(path: "sjel-private", directoryHint: .isDirectory)
    static let macProject = repoRoot.appending(path: "mac/Sjel", directoryHint: .isDirectory)
    static let mobileProject = repoRoot.appending(path: "ios/Sjel", directoryHint: .isDirectory)

    /// `shell/release` checks out, builds and tags every release here. The working copy is never installed.
    static let releaseTool = repoRoot.appending(path: "shell/release")
    static let releaseCheckout = URL.homeDirectory.appending(path: ".local/state/sjel/release/sjel", directoryHint: .isDirectory)
    static let releaseMacProject = releaseCheckout.appending(path: "mac/Sjel", directoryHint: .isDirectory)
    static let releaseMobileProject = releaseCheckout.appending(path: "ios/Sjel", directoryHint: .isDirectory)

    // Keep existing data locations independent of the display name; migrate legacy Smiverk folder once.
    static let photoReviewState = PhotoReviewStorage.stateDirectory()
    static let securityRelativePath = "Areas/Digital/Security"
    static let securityNotes = vault.appending(path: securityRelativePath)

    /// Keep a sample vault separate from the owner's reports. Match security/report_paths.py.
    static func securityReports(for root: URL) -> URL {
        let notes = root.appending(path: securityRelativePath)
        guard root.standardizedFileURL.path == vault.standardizedFileURL.path,
              ProcessInfo.processInfo.environment["SJEL_VAULT"]?.isEmpty != false else { return notes }
        return reportFolder(notes: notes, setting: URL.homeDirectory.appending(path: ".config/sjel/security-reports"))
    }

    static func reportFolder(notes: URL, setting: URL) -> URL {
        guard let saved = try? String(contentsOf: setting, encoding: .utf8) else { return notes }
        let path = saved.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/"), !path.contains("\n"), !path.contains("\r") else { return notes }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    static let healthSnapshot = vault.appending(path: ".smiverk-health.json")

    /// `SJEL_VAULT` overrides the default, as in the Sjel scripts. Only a launch from a
    /// shell sees it: a Finder or Dock launch always uses the iCloud vault.
    static let vault: URL = {
        if let path = ProcessInfo.processInfo.environment["SJEL_VAULT"], !path.isEmpty {
            return URL(filePath: path, directoryHint: .isDirectory)
        }
        return URL.homeDirectory.appending(path: "Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault")
    }()

    /// The web app on the homelab. `SJEL_WEB_URL` overrides the saved address. Another vault, such as a test vault,
    /// never uses the real app.
    static let webApp: URL? = {
        let environment = ProcessInfo.processInfo.environment
        if let address = environment["SJEL_WEB_URL"], !address.isEmpty { return URL(string: address) }
        guard environment["SJEL_VAULT"]?.isEmpty != false else { return nil }
        let saved = try? String(contentsOf: .homeDirectory.appending(path: ".config/sjel/web-url"), encoding: .utf8)
        return saved.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }()

    /// The records of the web app, with their copy on this Mac.
    private static let recordFolder = webApp.map { app in
        // An app with sample data must not meet the copy of the real one.
        URL.applicationSupportDirectory.appending(path: "Sjel/Records/\(app.host() ?? "app")-\(app.port ?? 443)")
    }
    static let records = webApp.flatMap { app in recordFolder.map { RecordStore(server: app, folder: $0) } }
    static let sharedItems = recordFolder.map { SharedItemQueue(folder: $0.appending(path: "Shared items")) }
    /// The running or next trip of the web app, with its copy on this Mac.
    static let trips = webApp.map { SavedAnswer<TripCopy>(server: $0, folder: tripFolder($0)) }
    /// Changes that trip.
    static let tripEditor = webApp.map { TripEditor(server: $0, folder: tripFolder($0)) }
    private static func tripFolder(_ app: URL) -> URL {
        .applicationSupportDirectory.appending(path: "Sjel/Trips/\(app.host() ?? "app")-\(app.port ?? 443)")
    }
    /// How projects, tools and packages connect. The copy names projects, so it stays in the app's own folder.
    static let map: SavedAnswer<HomelabMap>? = homelabAnswer()
    static let mapScreen: SavedAnswer<HomelabMapScreen>? = homelabAnswer()
    /// Trips, places, films and events for the map. It never holds people.
    static let explore: SavedAnswer<ExploreSnapshot>? = homelabAnswer()
    /// When the owner works and has time.
    static let hours: SavedAnswer<PlanHours>? = homelabAnswer()
    private static func homelabAnswer<Answer: HomelabAnswer>() -> SavedAnswer<Answer>? {
        webApp.map { app in
            SavedAnswer(server: app, folder: .applicationSupportDirectory.appending(path: "Sjel/Homelab/\(app.host() ?? "app")-\(app.port ?? 443)"))
        }
    }
    /// The page of a trip, where it can be changed. The app has no editor for trips yet.
    static func tripPage(_ id: String) -> URL? { webApp?.appending(path: "trips/\(id)") }

    /// The items with their photos and 3D scans from the vault.
    static let gear: @Sendable ([SharedRecord]) -> [GearItem] = { GearItem.all($0, vault: vault) }

    /// In Sjel's iCloud folder. A test vault gets an empty list at each start.
    static let packingList: URL = {
        let isReal = ProcessInfo.processInfo.environment["SJEL_VAULT"]?.isEmpty != false
        return PackingList.url(folder: isReal ? PackingList.macFolder : nil, fallback: .temporaryDirectory.appending(path: UUID().uuidString))
    }()

    /// Opens a note by its path in the vault.
    static func openInObsidian(_ relativePath: String) {
        var components = URLComponents(string: "obsidian://open")
        components?.queryItems = [
            URLQueryItem(name: "vault", value: vault.lastPathComponent),
            URLQueryItem(name: "file", value: relativePath),
        ]
        NSWorkspace.shared.open(components?.url ?? vault.appending(path: relativePath))
    }

    static func isUnder(_ file: URL, in directory: URL) -> Bool {
        let parent = directory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let path = file.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return path.count >= parent.count && zip(path, parent).allSatisfy {
            $0.compare($1, options: .caseInsensitive) == .orderedSame
        }
    }
}

// Here and not in Subprocess.swift, because `storage-report` compiles that file without the app's paths.
extension Subprocess {
    /// Runs a script of this repository with the system Python, off the main actor.
    static func python(_ arguments: [String], environment: [String: String]? = nil, input: Data? = nil,
                       priority: TaskPriority = .userInitiated) async throws -> Output {
        let repo = SjelPaths.repoRoot
        return try await Task.detached(priority: priority) {
            try run("/usr/bin/python3", arguments: arguments, in: repo, environment: environment, input: input)
        }.value
    }
}
