import CoreLocation
import CryptoKit
import Foundation

struct TripVaultNote: Identifiable, Sendable {
    let id: String // Vault-relative filename, including .md.
    let url: URL
    let title: String
    let timeZone: TimeZone
    let dates: DateInterval?
}

struct TripPlaceLink: Codable, Equatable, Sendable {
    let path: String
    let title: String

    var wikiLink: String { "[[\(path)|\(title)]]" }
}

struct TripPlace: Sendable {
    let link: TripPlaceLink
    let latitude: Double
    let longitude: Double

    static func suggestion(for location: TripPhotoInput.Location, among places: [Self]) -> Self? {
        // Stay conservative: no suggestion for a low-accuracy fix or multiple plausible places.
        guard (location.horizontalAccuracy ?? 0) <= 150 else { return nil }
        let point = CLLocation(latitude: location.latitude, longitude: location.longitude)
        let nearby = places.filter {
            point.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) <= 150
        }
        return nearby.count == 1 ? nearby.first : nil
    }
}

enum TripVaultNotes {
    static let plansPath = "Atlas/Events/Trips"
    static let placesPath = "Atlas/Places"

    static func plans(in vault: URL) throws -> [TripVaultNote] {
        try files(in: plansPath, vault: vault)
            .compactMap { try? plan($0, in: vault) }
            .sorted {
                if $0.dates?.start != $1.dates?.start { return ($0.dates?.start ?? .distantPast) > ($1.dates?.start ?? .distantPast) }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
    }

    static func plan(_ url: URL, in vault: URL, defaultTimeZone: TimeZone = .current) throws -> TripVaultNote {
        let vault = vault.resolvingSymlinksInPath().standardizedFileURL
        let trip = url.standardizedFileURL
        let directory = vault.appending(path: plansPath)
        let relative = trip.pathComponents.dropFirst(vault.pathComponents.count)
        guard relative.count >= 4, relative.prefix(3).joined(separator: "/") == plansPath,
              trip.pathExtension.lowercased() == "md", relative.allSatisfy(isSafeLinkComponent)
        else { throw TripPhotoJournalPlan.JournalError.invalidTrip }
        guard isDirect(trip), isDirect(directory) else { throw TripPhotoJournalPlan.JournalError.unsafePath }
        guard SjelPaths.isUnder(trip, in: directory),
              try trip.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw TripPhotoJournalPlan.JournalError.invalidTrip }
        let text = try String(contentsOf: trip, encoding: .utf8)
        guard field("type", in: text) == "event", field("kind", in: text) == "trip"
        else { throw TripPhotoJournalPlan.JournalError.invalidTrip }
        let zone = field("calendar_time_zone", in: text).flatMap(TimeZone.init(identifier:)) ?? defaultTimeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let start = day(field("date_start", in: text), zone: zone)
        let end = day(field("date_end", in: text), zone: zone) ?? start
        let dates: DateInterval?
        if let start, let end, end >= start, let nextDay = calendar.date(byAdding: .day, value: 1, to: end) {
            dates = DateInterval(start: start, end: nextDay)
        } else { dates = nil }
        return TripVaultNote(id: relative.joined(separator: "/"), url: trip,
                             title: trip.deletingPathExtension().lastPathComponent, timeZone: zone, dates: dates)
    }

    static func places(in vault: URL) throws -> [TripPlace] {
        let root = vault.resolvingSymlinksInPath().standardizedFileURL
        return try files(in: placesPath, vault: root).compactMap { url in
            let relative = url.standardizedFileURL.pathComponents.dropFirst(root.pathComponents.count)
            guard relative.prefix(2).joined(separator: "/") == placesPath, relative.count >= 3,
                  relative.allSatisfy(isSafeLinkComponent), let file = relative.last,
                  let text = try? String(contentsOf: url, encoding: .utf8), field("type", in: text) == "place",
                  let coordinates = coordinatePair(in: text) else { return nil }
            let title = (file as NSString).deletingPathExtension
            let path = (relative.joined(separator: "/") as NSString).deletingPathExtension
            return TripPlace(link: .init(path: path, title: title),
                             latitude: coordinates.0, longitude: coordinates.1)
        }
    }

    private static func files(in path: String, vault: URL) throws -> [URL] {
        let root = vault.resolvingSymlinksInPath().standardizedFileURL.appending(path: path, directoryHint: .isDirectory)
        guard isDirect(root) else { throw TripPhotoJournalPlan.JournalError.unsafePath }
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                              options: .skipsHiddenFiles) else { return [] }
        var urls: [URL] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true,
                  !(values.isDirectory == true && url.lastPathComponent == "Assets") else {
                enumerator.skipDescendants()
                continue
            }
            if values.isRegularFile == true, url.pathExtension.lowercased() == "md" { urls.append(url) }
        }
        return urls
    }

    private static func day(_ value: String?, zone: TimeZone) -> Date? {
        guard let value, value.count >= 10 else { return nil }
        let day = String(value.prefix(10))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: day), formatter.string(from: date) == day else { return nil }
        return date
    }

    private static func frontmatter(_ text: String) -> ArraySlice<Substring>? {
        let lines = text.split(whereSeparator: \.isNewline)
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return nil }
        return lines[1..<end]
    }

    static func field(_ name: String, in text: String) -> String? {
        let prefix = "\(name):"
        guard let lines = frontmatter(text) else { return nil }
        let matches = lines.filter { $0.hasPrefix(prefix) }
        guard matches.count == 1, let line = matches.first else { return nil }
        return unquote(line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces))
    }

    private static func coordinatePair(in text: String) -> (Double, Double)? {
        guard let lines = frontmatter(text), let scalar = field("coordinates", in: text) else { return nil }
        let values: [String]
        if scalar.hasPrefix("["), scalar.hasSuffix("]") {
            values = scalar.dropFirst().dropLast().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        } else if scalar.isEmpty, let row = lines.firstIndex(where: { $0.hasPrefix("coordinates:") }) {
            values = lines.dropFirst(row - lines.startIndex + 1).prefix { $0.hasPrefix(" ") || $0.hasPrefix("-") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .compactMap { $0.hasPrefix("- ") ? String($0.dropFirst(2)) : nil }
        } else { return nil }
        guard values.count == 2, let lat = Double(unquote(values[0])), let lon = Double(unquote(values[1])),
              (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        return (lat, lon)
    }

    private static func unquote(_ value: String) -> String {
        if let decoded = try? JSONDecoder().decode(String.self, from: Data(value.utf8)) { return decoded }
        if value.hasPrefix("'"), value.hasSuffix("'"), value.count >= 2 {
            return value.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
        }
        return value
    }

    static func isSafeLinkComponent(_ component: String) -> Bool {
        !component.isEmpty && !component.hasPrefix(".")
            && component.rangeOfCharacter(from: CharacterSet(charactersIn: "[]#|^\\").union(.newlines)) == nil
    }

    static func isDirect(_ url: URL) -> Bool {
        url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

struct TripPhotoDraft: Codable, Equatable, Sendable {
    struct Pick: Codable, Identifiable, Equatable, Sendable {
        let id: String
        let label: String
    }

    var dates: DateInterval?
    var albumIDs: [String] = []
    var picks: [Pick] = []

    mutating func toggle(_ pick: Pick) {
        if let index = picks.firstIndex(where: { $0.id == pick.id }) { picks.remove(at: index) }
        else { picks.append(pick) }
    }
}

struct TripPhotoDraftStore {
    let folder: URL

    init(vault: URL, trip: TripVaultNote,
         root: URL = SjelPaths.photoReviewState.appending(path: "Trips")) {
        folder = root.appending(path: Self.key(vault.resolvingSymlinksInPath().standardizedFileURL.path + "\n" + trip.id))
    }

    private var file: URL { folder.appending(path: "draft.json") }

    func load() throws -> TripPhotoDraft? {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        let draft = try JSONDecoder().decode(TripPhotoDraft.self, from: data)
        guard Set(draft.picks.map(\.id)).count == draft.picks.count, Set(draft.albumIDs).count == draft.albumIDs.count,
              draft.dates.map({ $0.duration > 0 }) ?? true else { throw CocoaError(.fileReadCorruptFile) }
        return draft
    }

    func save(_ draft: TripPhotoDraft) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(draft).write(to: file, options: .atomic)
    }

    func reviewFile(for draft: TripPhotoDraft) -> URL {
        let dates = draft.dates.map { "\($0.start.timeIntervalSinceReferenceDate)/\($0.end.timeIntervalSinceReferenceDate)" } ?? "no-dates"
        return folder.appending(path: "review-\(Self.key(([dates] + draft.albumIDs.sorted()).joined(separator: "\n"))).json")
    }

    private static func key(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
}
