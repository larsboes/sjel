import CryptoKit
import Foundation

struct TripPhotoInput: Sendable {
    struct Original: Sendable {
        let url: URL
        let name: String
        let role: String
        let contentType: String
    }

    struct Location: Codable, Equatable, Sendable {
        let latitude: Double
        let longitude: Double
        let altitude: Double?
        let horizontalAccuracy: Double?
    }

    let originals: [Original] // Primary still first; companion resources follow.
    let displayPreview: URL?
    let capturedAt: Date?
    let modifiedAt: Date?
    let location: Location?
}

struct TripPhotoEntry: Codable, Equatable, Identifiable, Sendable {
    struct Original: Codable, Equatable, Sendable {
        let file: String
        let originalName: String
        let role: String
        let contentType: String
        let sha256: String
    }

    let id: String
    let originals: [Original]
    let displayFile: String
    let capturedAt: Date?
    let modifiedAt: Date?
    let location: TripPhotoInput.Location?
    var place: TripPlaceLink? = nil
}

struct TripPhotoJournalPlan: Sendable {
    private struct Manifest: Codable, Sendable {
        let version: Int
        let trip: String
        let timeZone: String
        var photos: [TripPhotoEntry]
    }
    private struct State: Equatable, Sendable {
        let note: Data?
        let manifest: Data?
    }

    enum JournalError: LocalizedError {
        case invalidTrip, unsafePath, conflictingJournal, changedSincePreview, missingOriginal

        var errorDescription: String? {
            switch self {
            case .invalidTrip: "Choose a trip plan with type: event and kind: trip under Atlas/Events/Trips."
            case .unsafePath: "This path cannot be used safely as a journal or attachment path."
            case .conflictingJournal: "The existing gallery, photo index, or attachments no longer match. Check the journal and its Assets folder in Obsidian before retrying. Nothing was overwritten."
            case .changedSincePreview: "The journal changed after the preview. Prepare a new preview before saving."
            case .missingOriginal: "A selected photo has no available unmodified original."
            }
        }
    }

    let noteURL: URL
    let assetURL: URL
    let journalPath: String
    let tripLink: String
    let newEntries: [TripPhotoEntry]
    let alreadyAttached: Int
    let skippedDuplicates: Int
    let gallery: String
    let timeZone: String
    var journalExists: Bool { before.note != nil }
    private let before: State
    private let manifest: Manifest
    private let updatedNote: String
    private let assetPath: String
    private let files: [(source: URL, name: String)]
    private var manifestURL: URL { assetURL.appending(path: "trip-photos.json") }

    func displaySource(for entry: TripPhotoEntry) -> URL? {
        files.first { $0.name == entry.displayFile }?.source
    }

    static func canEmbed(_ filename: String) -> Bool {
        let suffix = (filename as NSString).pathExtension.lowercased()
        return ["avif", "bmp", "gif", "jpeg", "jpg", "png", "svg", "webp"].contains(suffix)
    }

    private static let startMarker = "<!-- smiverk:trip-photos:start -->"
    private static let endMarker = "<!-- smiverk:trip-photos:end -->"

    init(vaultRoot: URL, tripNote: URL, photos: [TripPhotoInput], defaultTimeZone: TimeZone = .current) throws {
        let vault = vaultRoot.resolvingSymlinksInPath().standardizedFileURL
        let trip = try TripVaultNotes.plan(tripNote, in: vault, defaultTimeZone: defaultTimeZone)
        let title = trip.title
        let stem = "\(title) — Trip Journal"
        let ownerPath = "Journal/Reflections"
        assetPath = "\(ownerPath)/Assets/\(stem)"
        journalPath = "\(ownerPath)/\(stem).md"
        let vaultNote = vault.appending(path: journalPath)
        let assetFolder = vault.appending(path: assetPath, directoryHint: .isDirectory)
        let index = assetFolder.appending(path: "trip-photos.json")
        guard [vaultNote, assetFolder, index].allSatisfy(TripVaultNotes.isDirect) else { throw JournalError.unsafePath }
        noteURL = vaultNote
        assetURL = assetFolder
        let tripRef = "[[\((trip.id as NSString).deletingPathExtension)]]"
        tripLink = tripRef

        let existing = try Self.readState(note: vaultNote, manifest: index)
        before = existing
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        var manifest = try existing.manifest.map { data in
            guard let index = try? decoder.decode(Manifest.self, from: data) else { throw JournalError.conflictingJournal }
            return index
        } ?? Manifest(version: 1, trip: tripRef, timeZone: trip.timeZone.identifier, photos: [])
        guard manifest.version == 1, manifest.trip == tripRef, TimeZone(identifier: manifest.timeZone) != nil,
              Set(manifest.photos.map(\.id)).count == manifest.photos.count,
              manifest.photos.allSatisfy({ entry in
                  !entry.originals.isEmpty && (entry.originals.map(\.file) + [entry.displayFile]).allSatisfy { name in
                      Self.isAssetName(name) && TripVaultNotes.isDirect(assetFolder.appending(path: name))
                          && FileManager.default.fileExists(atPath: assetFolder.appending(path: name).path)
                  }
              }) else { throw JournalError.conflictingJournal }
        timeZone = manifest.timeZone
        let existingNote = try existing.note.map { data in
            guard let text = String(data: data, encoding: .utf8), TripVaultNotes.field("trip", in: text) == tripRef else {
                throw JournalError.conflictingJournal
            }
            return text
        }
        let oldGallery = manifest.photos.isEmpty ? nil : Self.render(manifest, assetPath: assetPath)
        if oldGallery != nil && existingNote == nil { throw JournalError.conflictingJournal }
        var entries: [TripPhotoEntry] = []
        var staged: [(URL, String)] = []
        let attached = Set(manifest.photos.map(\.id))
        var seen = attached
        var attachedCount = 0
        for photo in photos {
            guard !photo.originals.isEmpty else { throw JournalError.missingOriginal }
            let hashes = try photo.originals.map { try Self.sha256(file: $0.url) }
            let fingerprint = Self.hex(SHA256.hash(data: Data(zip(photo.originals, hashes)
                .map { "\($0.role):\($1)" }.joined(separator: "\n").utf8)))
            if attached.contains(fingerprint) { attachedCount += 1; continue }
            guard seen.insert(fingerprint).inserted else { continue }
            let originals = zip(photo.originals.indices, hashes).map { offset, hash in
                let original = photo.originals[offset]
                let suffix = (original.name as NSString).pathExtension.lowercased()
                let ext = !suffix.isEmpty && Self.isAssetName(suffix) ? ".\(suffix)" : ""
                let name = "\(fingerprint)-\(offset + 1)\(ext)"
                staged.append((original.url, name))
                return TripPhotoEntry.Original(file: name, originalName: original.name, role: original.role,
                                               contentType: original.contentType, sha256: hash)
            }
            var display = originals[0].file
            if let preview = photo.displayPreview {
                display = "\(fingerprint)-preview.jpg"
                staged.append((preview, display))
            }
            entries.append(TripPhotoEntry(id: fingerprint, originals: originals, displayFile: display,
                                          capturedAt: photo.capturedAt, modifiedAt: photo.modifiedAt,
                                          location: photo.location))
        }
        newEntries = entries
        alreadyAttached = attachedCount
        skippedDuplicates = photos.count - entries.count - attachedCount
        files = staged
        manifest.photos.append(contentsOf: entries)
        self.manifest = manifest
        gallery = Self.render(manifest, assetPath: assetPath)
        let text = existingNote ?? """
            ---
            type: journal
            summary: \(Self.quoted("Photos and reflections from \(title)."))
            categories: ["[[Journal/Journal|Journal]]"]
            trip: \(Self.quoted(tripRef))
            ---

            # \(stem)

            Plan: \(tripRef)
            """
        updatedNote = try Self.mergeGallery(gallery, replacing: oldGallery, in: text)
    }

    func save(placeLinks: [String: TripPlaceLink] = [:]) throws {
        guard !newEntries.isEmpty else { return }
        var savedManifest = manifest
        let newIDs = Set(newEntries.map(\.id))
        for index in savedManifest.photos.indices where newIDs.contains(savedManifest.photos[index].id) {
            let id = savedManifest.photos[index].id
            savedManifest.photos[index].place = placeLinks[id]
        }
        let rendered = Self.render(savedManifest, assetPath: assetPath)
        let note = try Self.mergeGallery(rendered, replacing: gallery, in: updatedNote)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let manifestData = try encoder.encode(savedManifest)
        func checkSnapshot() throws {
            guard [noteURL, assetURL, manifestURL].allSatisfy(TripVaultNotes.isDirect) else { throw JournalError.unsafePath }
            guard try Self.readState(note: noteURL, manifest: manifestURL) == before else {
                throw JournalError.changedSincePreview
            }
        }
        try checkSnapshot()
        let fm = FileManager.default
        try fm.createDirectory(at: assetURL, withIntermediateDirectories: true)
        var copied: [URL] = []
        var indexWritten = false
        do {
            for file in files {
                let destination = assetURL.appending(path: file.name)
                try fm.copyItem(at: file.source, to: destination) // Fails if it already exists.
                copied.append(destination)
            }
            try checkSnapshot()
            try manifestData.write(to: manifestURL, options: .atomic)
            indexWritten = true
            try Data(note.utf8).write(to: noteURL, options: .atomic)
        } catch {
            // Only unwind this save's writes; never replace or delete an existing attachment.
            if indexWritten {
                if let previous = before.manifest { try? previous.write(to: manifestURL, options: .atomic) }
                else { try? fm.removeItem(at: manifestURL) }
            }
            for url in copied { try? fm.removeItem(at: url) }
            throw error
        }
    }

    private static func render(_ manifest: Manifest, assetPath: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: manifest.timeZone)
        let ordered = manifest.photos.sorted {
            let lhs = $0.capturedAt ?? .distantFuture, rhs = $1.capturedAt ?? .distantFuture
            return lhs == rhs ? $0.id < $1.id : lhs < rhs
        }
        var lines = [startMarker]
        var previousDay: String?
        for entry in ordered {
            let day = entry.capturedAt.map(formatter.string(from:)) ?? "Unknown date"
            if day != previousDay { lines += ["", "### \(day)", ""]; previousDay = day }
            if canEmbed(entry.displayFile) {
                lines.append("![[\(assetPath)/\(entry.displayFile)]]")
            } else {
                lines.append("[[\(assetPath)/\(entry.displayFile)|Original still]]")
            }
            if let place = entry.place { lines.append("Place: \(place.wikiLink)") }
            for original in entry.originals where original.file != entry.displayFile {
                lines.append("[[\(assetPath)/\(original.file)|Original \(original.role)]]")
            }
            lines.append("")
        }
        lines.append(endMarker)
        return lines.joined(separator: "\n")
    }

    private static func mergeGallery(_ gallery: String, replacing old: String?, in note: String) throws -> String {
        let startCount = note.components(separatedBy: startMarker).count - 1
        let endCount = note.components(separatedBy: endMarker).count - 1
        if let old {
            guard startCount == 1, endCount == 1, let range = note.range(of: old) else { throw JournalError.conflictingJournal }
            return note.replacingCharacters(in: range, with: gallery)
        }
        guard startCount == 0, endCount == 0 else { throw JournalError.conflictingJournal }
        return note + (note.hasSuffix("\n") ? "\n" : "\n\n") + "## Photos\n\n\(gallery)\n"
    }

    private static func readState(note: URL, manifest: URL) throws -> State {
        func read(_ url: URL) throws -> Data? {
            do { return try Data(contentsOf: url) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        }
        return try State(note: read(note), manifest: read(manifest))
    }

    private static func quoted(_ string: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: (try? encoder.encode(string)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    private static func isAssetName(_ string: String) -> Bool {
        !string.isEmpty && !string.hasPrefix(".") && string.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46
        }
    }

    private static func sha256(file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty { hash.update(data: chunk) }
        return hex(hash.finalize())
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
