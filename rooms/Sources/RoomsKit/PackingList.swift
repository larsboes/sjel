import Foundation

/// The packing list of one trip: the kinds of trip and what is already in the bag. It is in `Packing.json` in Sjel's iCloud folder,
/// so both devices show the same ticks. The items themselves come from the gear.
public struct PackingList: Codable, Sendable, Equatable {
    public var schema = 1
    /// Empty shows every packable item.
    public var types: [String] = []
    /// Item names.
    public var packed: [String] = []

    public init() {}

    public enum Failure: LocalizedError {
        case newerFormat
        public var errorDescription: String? { "The packing list has a newer format. Update Sjel." }
    }

    // MARK: File

    /// The iPhone app names this container in its entitlements. The Mac app opens the same folder by its path.
    public static let container = "iCloud.io.github.larsboes.sjel"
    public static let macFolder = URL.libraryDirectory
        .appending(path: "Mobile Documents/iCloud~io~github~larsboes~sjel/Documents", directoryHint: .isDirectory)

    /// Without the iCloud folder, the list stays on this device.
    public static func url(folder: URL?, fallback: URL = .applicationSupportDirectory.appending(path: "Sjel", directoryHint: .isDirectory)) -> URL {
        (folder ?? fallback).appending(path: "Packing.json")
    }

    public static func read(_ url: URL) throws -> PackingList {
        guard FileManager.default.fileExists(atPath: url.path) else { return PackingList() }
        // The coordinated read downloads a file that is only in iCloud.
        var coordination: NSError?
        var data = Result<Data, any Error> { Data() }
        NSFileCoordinator().coordinate(readingItemAt: url, error: &coordination) { url in data = Result { try Data(contentsOf: url) } }
        if let coordination { throw coordination }
        let list = try JSONDecoder().decode(PackingList.self, from: data.get())
        guard list.schema <= 1 else { throw Failure.newerFormat }
        return list
    }

    public func write(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        var coordination: NSError?
        var failure: (any Error)?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordination) { url in
            do { try data.write(to: url, options: .atomic) } catch { failure = error }
        }
        if let error = coordination ?? failure { throw error }
    }

    /// Changes the saved list, not the one on the screen, so a tick from the other device is not lost.
    static func update(_ url: URL, _ change: (inout PackingList) -> Void) throws {
        var list = try read(url)
        change(&list)
        try list.write(to: url)
    }

    // MARK: Items

    /// Every kind of trip in use, without `all`.
    public static func types(in items: [GearItem]) -> [String] {
        Set(items.filter(isPackable).flatMap(\.details.tripTypes)).subtracting(["all"]).sorted()
    }

    static func isPackable(_ item: GearItem) -> Bool { item.status == "owned" && item.details.isPackable }

    /// The owned, packable items for these kinds of trip. An item for `all` trips is always in.
    public func items(from all: [GearItem]) -> [GearItem] {
        all.filter { item in
            Self.isPackable(item) && (types.isEmpty || item.details.tripTypes.contains("all") || !Set(types).isDisjoint(with: item.details.tripTypes))
        }
    }

    private static let places = [("wearing", "Wearing"), ("carry-on", "Carry-On"), ("main", "Main Bag"), ("checked", "Checked Bag")]

    public func sections(from all: [GearItem]) -> [GearSection] {
        let groups = Dictionary(grouping: items(from: all), by: \.details.packLocation)
        let known = Self.places.compactMap { name, title in groups[name].map { (title, $0) } }
        let other = groups.filter { name, _ in !name.isEmpty && !Self.places.contains { $0.0 == name } }
            .sorted { $0.key < $1.key }.map { ($0.key.capitalized, $0.value) }
        let open = groups[""].map { [("No Bag Yet", $0)] } ?? []
        return (known + other + open).map { title, items in
            GearSection(title: title, groups: [.init(title: "", items: items)])
        }
    }

    public struct Weight: Equatable, Sendable {
        public var bagG = 0
        public var wornG = 0
        /// Items without a weight, so the total is too low by them.
        public var unknown = 0
    }

    public func weight(of items: [GearItem]) -> Weight {
        items.reduce(into: Weight()) { sum, item in
            guard let grams = item.details.weightG, grams > 0 else { sum.unknown += 1; return }
            if item.details.packLocation == "wearing" { sum.wornG += grams } else { sum.bagG += grams }
        }
    }
}

/// Reads and changes the packing list away from the main thread, one change after the other.
public actor PackingStore {
    private let url: URL
    public init(_ url: URL) { self.url = url }
    public func read() throws -> PackingList { try PackingList.read(url) }
    public func update(_ change: @Sendable (inout PackingList) -> Void) throws { try PackingList.update(url, change) }
}
