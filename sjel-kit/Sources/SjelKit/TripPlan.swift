import CryptoKit
import Foundation

/// A trip as its owner holds it: the homelab (`HomelabTrip`) or a note in the vault. The apps only display it.
/// The stop rules for a note match the `trip-map` plugin in `obsidian-config`: a day note links its stops in order.
public struct TripPlan: Equatable, Sendable {
    public struct Stop: Identifiable, Equatable, Sendable {
        public var id: String { name }
        public let name: String
        public let summary: String?
        public let kind: String?
        public let latitude: Double?
        public let longitude: Double?
        /// Only a plan from the homelab can have times.
        public let time: TripTime
        /// The place among the stops and legs of its day, as the plan lists them. Nil for a stop from a note.
        let order: Int?
        /// Names the stop in a change. Nil for a stop that no change can move: one from a note, a stay or a pinned place.
        public let itemID: String?

        init(name: String, summary: String?, kind: String?, latitude: Double?, longitude: Double?, time: TripTime = TripTime(), order: Int? = nil, itemID: String? = nil) {
            self.name = name
            self.summary = summary
            self.kind = kind
            self.latitude = latitude
            self.longitude = longitude
            self.time = time
            self.order = order
            self.itemID = itemID
        }

        public var hasCoordinates: Bool { latitude != nil && longitude != nil }
    }

    public struct Day: Identifiable, Equatable, Sendable {
        public var id: Date { date }
        public let date: Date
        public let title: String?
        public let stops: [Stop]
        /// The stay of the night before and of the coming night. A vault note does not say, so its hotels are in `pinned`.
        public let wakesAt: Stop?
        public let sleepsAt: Stop?
        public let notes: [String]
        /// Names the day in a change. Nil for a day from a note.
        public let dayID: String?

        init(date: Date, title: String?, stops: [Stop], wakesAt: Stop? = nil, sleepsAt: Stop? = nil, notes: [String] = [], dayID: String? = nil) {
            self.date = date
            self.title = title
            self.stops = stops
            self.wakesAt = wakesAt
            self.sleepsAt = sleepsAt
            self.notes = notes
            self.dayID = dayID
        }

        /// Both stays, or the one that holds before and after this day.
        public var stays: [Stop] { [wakesAt?.name == sleepsAt?.name ? nil : wakesAt, sleepsAt].compactMap { $0 } }
    }

    public enum Phase: Equatable, Sendable { case upcoming(days: Int), running, past }

    public let title: String
    public let start: Date
    public let end: Date
    public let days: [Day]
    /// Hotels, and stations that no day names. They belong to every day.
    public let pinned: [Stop]
    /// The trip note, relative to the vault. Empty for a trip from the homelab.
    public let relativePath: String
    /// The text of the trip with its booked legs.
    public let markdown: String
    public let cover: URL?
    /// The days start at midnight here. A trip from the homelab has its own time zone.
    public let calendar: Calendar

    public func phase(now: Date = .now) -> Phase {
        let today = calendar.startOfDay(for: now)
        if today < start { return .upcoming(days: calendar.dateComponents([.day], from: today, to: start).day ?? 0) }
        return today <= end ? .running : .past
    }

    /// Every stop with coordinates, once, in travel order.
    public var mappedStops: [Stop] {
        var seen: Set<String> = []
        return (days.flatMap { $0.stops + $0.stays } + pinned).filter { $0.hasCoordinates && seen.insert($0.name).inserted }
    }

    // MARK: - Reading

    public static let tripsFolder = "Atlas/Events/Trips"

    /// A trip in the list. The note in the vault holds the rest.
    public struct Summary: Identifiable, Equatable, Sendable {
        public var id: String { relativePath }
        public let title: String
        public let start: Date
        public let end: Date
        public let relativePath: String
        /// The ID that this trip has in the web app: its `sjel_id`, or the one that `records-export/` makes from the path.
        public let tripID: String
        public let cover: URL?
    }

    /// Every trip note with dates, newest first. The iPhone uses them for past trips and to know the old note of a homelab trip.
    public static func summaries(root: URL, calendar: Calendar = .current) -> [Summary] {
        let index = NoteIndex(root: root)
        return trips(in: index, calendar).sorted { $0.end > $1.end }.map { summary($0, index) }
    }

    private static func summary(_ trip: TripNote, _ index: NoteIndex) -> Summary {
        let path = index.relativePath(trip.url)
        let name = trip.note["title"] ?? trip.url.deletingPathExtension().lastPathComponent
        return Summary(title: withoutDate(name), start: trip.start, end: trip.end,
                       relativePath: path, tripID: trip.note["sjel_id"] ?? recordID(path), cover: cover(trip, index))
    }

    /// "Berlin — 2026-10-25" is "Berlin". A list shows the date beside the title.
    static func withoutDate(_ title: String) -> String {
        let short = title.replacing(/\s*[—–-]\s*\d{4}-\d{2}-\d{2}$/, with: "")
        return short.isEmpty ? title : short
    }

    private static func cover(_ trip: TripNote, _ index: NoteIndex) -> URL? {
        (trip.note["cover"] ?? trip.note["photos"]).flatMap { links(in: $0).first }.flatMap { index.file(named: $0) }
    }

    /// The version 5 UUID that `records-export/records_export.py` (`give_ids`) makes from the path of a note.
    static func recordID(_ relativePath: String) -> String {
        let namespace = UUID(uuidString: "5B0D6C1E-3F55-4C0E-9A57-0F6F2F6F7A11")!
        var bytes = withUnsafeBytes(of: namespace.uuid) { Array($0) } + Array(relativePath.precomposedStringWithCanonicalMapping.utf8)
        bytes = Array(Insecure.SHA1.hash(data: bytes).prefix(16))
        bytes[6] = bytes[6] & 0x0F | 0x50
        bytes[8] = bytes[8] & 0x3F | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }.uuidString.lowercased()
    }

    private static func trips(in index: NoteIndex, _ calendar: Calendar) -> [TripNote] {
        index.notes(in: tripsFolder).compactMap { url in
            guard let frontmatter = readFrontmatter(at: url) else { return nil }
            let note = Properties(frontmatter)
            guard let start = note.date("date_start", calendar), let end = note.date("date_end", calendar), end >= start else { return nil }
            return TripNote(url: url, note: note, start: start, end: end)
        }
    }

    /// The running trip, else the next one. Reads files, so call it off the main actor.
    public static func current(root: URL, now: Date = .now, calendar: Calendar = .current) -> TripPlan? {
        let index = NoteIndex(root: root)
        let today = calendar.startOfDay(for: now)
        let trips = trips(in: index, calendar)
        let pick = trips.filter { $0.start <= today && today <= $0.end }.min { $0.end < $1.end }
            ?? trips.filter { $0.start > today }.min { $0.start < $1.start }
        return pick.map { read($0, index: index, calendar: calendar) }
    }

    private struct TripNote {
        let url: URL
        let note: Properties
        let start: Date
        let end: Date
    }

    private static func read(_ trip: TripNote, index: NoteIndex, calendar: Calendar) -> TripPlan {
        let name = trip.url.deletingPathExtension().lastPathComponent
        let isTrip = { (link: String) in link.caseInsensitiveCompare(name) == .orderedSame }
        let tripMarkdown = (try? String(contentsOf: trip.url, encoding: .utf8)) ?? ""

        // Place notes that name this trip, by lowercase note name. Read only frontmatter so
        // unrelated Atlas notes don't load full markdown bodies into memory.
        var places: [String: Stop] = [:]
        for file in index.notes(in: "Atlas", excluding: ["Atlas/Items"]) where file != trip.url {
            guard let frontmatter = readFrontmatter(at: file) else { continue }
            let place = Properties(frontmatter)
            guard let trips = place["trips"], links(in: trips).contains(where: isTrip) else { continue }
            let numbers = (place["coordinates"] ?? "").split { !"-.0123456789".contains($0) }.compactMap { Double($0) }
            let isPoint = numbers.count == 2 && abs(numbers[0]) <= 90 && abs(numbers[1]) <= 180
            let title = file.deletingPathExtension().lastPathComponent
            places[title.lowercased()] = Stop(name: title, summary: place["summary"], kind: place["kind"],
                                              latitude: isPoint ? numbers[0] : nil, longitude: isPoint ? numbers[1] : nil)
        }

        var linked: Set<String> = []
        let planned = index.notes(in: tripsFolder).compactMap { file -> Day? in
            guard file != trip.url, let frontmatter = readFrontmatter(at: file) else { return nil }
            let header = Properties(frontmatter)
            guard let number = header["day"].flatMap({ Int($0) }) else { return nil }
            guard let text = try? String(contentsOf: file, encoding: .utf8), links(in: text).contains(where: isTrip) else { return nil }
            let day = Properties(text)
            let date = day.date("date", calendar) ?? calendar.date(byAdding: .day, value: number - 1, to: trip.start) ?? trip.start
            var seen: Set<String> = []
            let stops = links(in: day.body).compactMap { link -> Stop? in
                let place = link.lowercased()
                guard let stop = places[place], stop.kind != "hotel", seen.insert(place).inserted else { return nil }
                return stop
            }
            linked.formUnion(seen)
            return Day(date: date, title: dayTitle(file), stops: stops)
        }
        // A trip without day notes still shows each of its dates.
        var days: [Day] = []
        var date = trip.start
        while date <= trip.end, days.count < 60 {
            days.append(planned.first { calendar.isDate($0.date, inSameDayAs: date) } ?? Day(date: date, title: nil, stops: []))
            guard let next = calendar.date(byAdding: .day, value: 1, to: date) else { break }
            date = next
        }
        let hotels = places.values.filter { $0.kind == "hotel" }
        let stations = places.values.filter { $0.kind == "station" && !linked.contains($0.name.lowercased()) }
        return TripPlan(title: trip.note["title"] ?? name, start: trip.start, end: trip.end, days: days,
                        pinned: hotels.sorted { $0.name < $1.name } + stations.sorted { $0.name < $1.name },
                        relativePath: index.relativePath(trip.url), markdown: tripMarkdown, cover: cover(trip, index), calendar: calendar)
    }

    /// Reads only up through the closing `---` YAML frontmatter delimiter. Returns nil when a file
    /// does not start with frontmatter.
    static func readFrontmatter(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var buffer = Data()
        let chunkSize = 4096
        let maxBytes = 65_536
        while buffer.count < maxBytes {
            guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            buffer.append(chunk)
            let text = String(decoding: buffer, as: UTF8.self)
            guard text.hasPrefix("---") else { return nil }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return nil }
            if let close = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
                return lines[0...close].joined(separator: "\n")
            }
        }
        return nil
    }

    /// "2026-12-06 London - Westminster" becomes "Westminster".
    private static func dayTitle(_ file: URL) -> String? {
        let name = file.deletingPathExtension().lastPathComponent
        guard let range = name.range(of: " - ") else { return nil }
        let title = name[range.upperBound...].trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : title
    }

    /// Note names in `[[links]]`, in order, without folder, heading or alias. Embeds do not count.
    static func links(in text: String) -> [String] {
        text.matches(of: /(!?)\[\[([^\]|#]+)/).compactMap { match in
            guard match.1.isEmpty else { return nil }
            return match.2.split(separator: "/").last.map { $0.trimmingCharacters(in: .whitespaces) }
        }
    }
}

/// The front matter of a note, as raw text per property. A list becomes one comma-separated value.
struct Properties {
    private var values: [String: String] = [:]
    let body: String

    init(_ text: String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let close = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else {
            body = text
            return
        }
        body = lines[(close + 1)...].joined(separator: "\n")
        var name = ""
        for line in lines[1..<close] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if line.first == " " || line.first == "-" {
                let item = Self.unquoted(trimmed.hasPrefix("- ") ? String(trimmed.dropFirst(2)) : trimmed)
                let old = values[name] ?? ""
                values[name] = old.isEmpty ? item : old + ", " + item
            } else if let colon = line.firstIndex(of: ":") {
                name = String(line[..<colon])
                values[name] = Self.unquoted(String(line[line.index(after: colon)...]))
            }
        }
    }

    subscript(name: String) -> String? { values[name].flatMap { $0.isEmpty ? nil : $0 } }

    /// A plain `YYYY-MM-DD` as the start of that day.
    func date(_ name: String, _ calendar: Calendar) -> Date? {
        let parts = (self[name] ?? "").prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static func unquoted(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2, let quote = text.first, quote == "\"" || quote == "'", text.last == quote else { return text }
        return String(text.dropFirst().dropLast())
    }
}

private struct NoteIndex {
    let root: URL
    private let files: [URL]

    init(root: URL) {
        self.root = root.resolvingSymlinksInPath()
        let atlas = self.root.appending(path: "Atlas")
        let found = FileManager.default.enumerator(at: atlas, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        files = (found?.compactMap { ($0 as? URL)?.resolvingSymlinksInPath() } ?? []).sorted { $0.path < $1.path }
    }

    func notes(in folder: String, excluding: [String] = []) -> [URL] {
        let prefix = root.appending(path: folder).path + "/"
        let excludedPrefixes = excluding.map { root.appending(path: $0).path + "/" }
        return files.filter { file in
            file.pathExtension == "md"
                && file.path.hasPrefix(prefix)
                && !excludedPrefixes.contains { file.path.hasPrefix($0) }
        }
    }

    func file(named name: String) -> URL? { files.first { $0.lastPathComponent == name } }

    func relativePath(_ url: URL) -> String { String(url.path.dropFirst(root.path.count + 1)) }
}
