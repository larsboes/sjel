import Foundation
#if canImport(RoomsKit)
import RoomsKit
#endif

struct RoomCatalog: Sendable {
    struct FlatOption: Identifiable, Hashable, Sendable {
        let name: String
        let scansFolder: URL
        var id: URL { scansFolder }
    }

    let subject: String
    let folder: URL
    let noteURL: URL?
    let scans: [RoomScan]

    static func discoverFlats(vault: URL = SjelPaths.vault) -> [FlatOption] {
        let housing = vault.resolvingSymlinksInPath().appending(path: "Areas/Housing").standardizedFileURL
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: housing,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return children.compactMap { flatDir -> FlatOption? in
            guard let values = try? flatDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink == false else { return nil }
            let scansDir = flatDir.appending(path: "Scans")
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: scansDir.path, isDirectory: &isDir), isDir.boolValue else {
                return nil
            }
            return FlatOption(name: flatDir.lastPathComponent, scansFolder: scansDir)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func read(_ folder: URL, vault: URL = SjelPaths.vault) throws -> RoomCatalog {
        let housing = vault.resolvingSymlinksInPath().appending(path: "Areas/Housing").standardizedFileURL
        let flat = folder.deletingLastPathComponent().lastPathComponent
        let selected = folder.standardizedFileURL
        let expected = housing.appending(path: flat).appending(path: "Scans").standardizedFileURL
        guard !flat.isEmpty, !flat.hasPrefix("."), selected.lastPathComponent == "Scans",
              housing.path == housing.resolvingSymlinksInPath().path,
              selected.resolvingSymlinksInPath().path == expected.path else {
            throw RoomCatalogError.invalidFolder
        }

        let children = try FileManager.default.contentsOfDirectory(at: expected,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
        let scans = children.compactMap { child -> RoomScan? in
            let stamp = child.lastPathComponent
            // `yyyy-MM-dd_HHmm` from the iPhone app; `yyyy-MM-dd` for the scan imported from Sjel.
            guard stamp.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}(_[0-9]{4})?$"#, options: .regularExpression) != nil,
                  let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink == false else { return nil }
            let structureModel = localFile(child.appending(path: "structure.usdz"))
            let singleModel = localFile(child.appending(path: "room.usdz"))
                ?? localFile(child.appending(path: "captured-room.usdz"))
            let model = structureModel ?? singleModel

            let structureJSON = localFile(child.appending(path: "structure.json"), sizeLimit: 16 * 1024 * 1024)
            let roomJSON = localFile(child.appending(path: "room.json"), sizeLimit: 16 * 1024 * 1024)
            var summary: RoomSummary?
            var geometry: RoomGeometry?
            if let primaryJSON = structureJSON ?? roomJSON,
               let bytes = try? Data(contentsOf: primaryJSON, options: .mappedIfSafe) {
                let decoded = RoomGeometry.decodeSummaryAndGeometry(from: bytes)
                summary = decoded.summary
                geometry = decoded.geometry
            }
            if geometry == nil, structureJSON != nil, let roomJSON,
               let bytes = try? Data(contentsOf: roomJSON, options: .mappedIfSafe) {
                geometry = RoomGeometry.decodeSummaryAndGeometry(from: bytes).geometry
            }
            let isMultiRoom = structureModel != nil || structureJSON != nil || (summary?.rooms ?? 0) > 1
            var scan = RoomScan(
                stamp: stamp,
                folder: child,
                model: model,
                summary: summary,
                isMultiRoom: isMultiRoom,
                geometry: geometry
            )
            do {
                scan.objects = try readObjects(in: child)
            } catch {
                scan.objectDiagnostic = error.localizedDescription
            }
            return scan
        }.sorted { $0.stamp > $1.stamp }

        let note = housing.appending(path: flat).appending(path: "\(flat).md")
        let noteURL: URL?
        if isOwnRegularFile(note) {
            var link = URLComponents()
            link.scheme = "obsidian"
            link.host = "open"
            link.queryItems = [.init(name: "vault", value: vault.lastPathComponent),
                               .init(name: "file", value: "Areas/Housing/\(flat)/\(flat).md")]
            noteURL = link.url
        } else { noteURL = nil }
        return RoomCatalog(subject: flat, folder: expected, noteURL: noteURL, scans: scans)
    }

    static func readObjects(in folder: URL) throws -> [ScanObject] {
        struct Draft: Decodable {
            struct Coordinates: Decodable { let units: String }
            let coordinate_system: Coordinates?
            let schema_version: String?
            let room: ScanObjects
        }
        for name in ["objects.json", "draft.json"] {
            let url = folder.appending(path: name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard let file = localFile(url, sizeLimit: 16 * 1024 * 1024) else {
                throw ScanFormatError("\(name) is unavailable locally or too large to read.")
            }
            do {
                let bytes = try Data(contentsOf: file)
                let decoder = JSONDecoder()
                if name == "objects.json" { return try decoder.decode(ScanObjects.self, from: bytes).objects }
                let draft = try decoder.decode(Draft.self, from: bytes)
                if let version = draft.schema_version, version != "roomplan-capture/v1" {
                    throw ScanFormatError("Unsupported draft format ‘\(version)’.")
                }
                if let units = draft.coordinate_system?.units, units != "meters" {
                    throw ScanFormatError("Unsupported draft units ‘\(units)’.")
                }
                return draft.room.objects
            } catch {
                throw ScanFormatError("\(name): \(error.localizedDescription)")
            }
        }
        throw ScanFormatError("No furniture file (objects.json or draft.json) in this scan.")
    }

    private static func isOwnRegularFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink == false
    }

    private static func localFile(_ url: URL, sizeLimit: Int? = nil) -> URL? {
        guard isOwnRegularFile(url),
              let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .fileSizeKey]),
              values.isUbiquitousItem != true || values.ubiquitousItemDownloadingStatus == .current
                  || values.ubiquitousItemDownloadingStatus == .downloaded else { return nil }
        if let sizeLimit, (values.fileSize ?? Int.max) > sizeLimit { return nil }
        return url
    }
}

struct RoomScan: Identifiable, Sendable {
    let stamp: String
    let folder: URL
    /// Primary 3D model URL: `structure.usdz` for multi-room scans, otherwise `room.usdz` / `captured-room.usdz`.
    let model: URL?
    let summary: RoomSummary?
    var isMultiRoom: Bool = false
    var geometry: RoomGeometry? = nil
    var objectDiagnostic: String?
    var objects: [ScanObject] = []
    var id: String { stamp }
    var primaryModelURL: URL? { model }
    var title: String {
        stamp.count == 10 ? stamp
            : String(stamp.prefix(10)) + "  " + String(stamp.dropFirst(11).prefix(2)) + ":" + String(stamp.suffix(2))
    }
}

struct RoomSummary: Decodable, Equatable, Sendable {
    let walls: Int
    let doors: Int
    let windows: Int
    let objects: Int?
    let rooms: Int?

    init(walls: Int, doors: Int, windows: Int, objects: Int?, rooms: Int?) {
        self.walls = walls
        self.doors = doors
        self.windows = windows
        self.objects = objects
        self.rooms = rooms
    }

    private enum CodingKeys: String, CodingKey { case walls, doors, windows, objects, rooms }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        func count(_ key: CodingKeys) throws -> Int {
            let rows = try fields.nestedUnkeyedContainer(forKey: key)
            guard let count = rows.count else {
                throw DecodingError.dataCorruptedError(forKey: key, in: fields, debugDescription: "Unknown scan array size")
            }
            return count
        }
        if fields.contains(.walls) {
            walls = try count(.walls)
            doors = try count(.doors)
            windows = try count(.windows)
            objects = fields.contains(.objects) ? try count(.objects) : nil
            rooms = fields.contains(.rooms) ? try count(.rooms) : nil
        } else if fields.contains(.rooms) {
            let nested = try fields.decode([RoomSummary].self, forKey: .rooms)
            guard !nested.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .rooms, in: fields, debugDescription: "Empty structure rooms")
            }
            walls = nested.reduce(0) { $0 + $1.walls }
            doors = nested.reduce(0) { $0 + $1.doors }
            windows = nested.reduce(0) { $0 + $1.windows }
            let objectCounts = nested.compactMap(\.objects)
            objects = objectCounts.isEmpty ? nil : objectCounts.reduce(0, +)
            rooms = nested.count
        } else {
            walls = try count(.walls)
            doors = try count(.doors)
            windows = try count(.windows)
            objects = nil
            rooms = nil
        }
    }
}

enum RoomCatalogError: LocalizedError {
    case invalidFolder
    var errorDescription: String? { "Choose a Scans folder directly inside Vault → Areas → Housing → a flat." }
}
