import ImageIO
import PDFKit
import RoomsKit
import RoomsUI
import SjelKit
import UIKit
import UniformTypeIdentifiers

/// What a save wrote.
struct SavedCapture: Equatable, Sendable {
    /// The name of the item, or nil when a document went to the inbox.
    let item: String?
    let isNew: Bool
    /// Vault-relative paths.
    let files: [String]
}

extension VaultFiles {
    static let documentInbox = "Resources/Inbox/Documents"
    /// Longer sides of a document page are scaled down to this. An A4 page then has about 220 dpi.
    private static let pagePixels = 2600

    /// The name itself, or a numbered one if an item has it already.
    static func freeItemName(_ name: String, in items: [GearItem]) throws -> String {
        let taken = Set(items.map { $0.name.lowercased() })
        for number in 1...999 {
            let candidate = number == 1 ? name : "\(name) \(number)"
            if !taken.contains(candidate.lowercased()) { return candidate }
        }
        throw ScanError("There are too many items named \(name).")
    }

    /// Stores the photos and the document pages (as one PDF) in `Atlas/Items/Assets/<name>/`. Then it adds the item to the
    /// web app, or adds the files to `existing`. An existing item keeps its values. Only an empty room or shelf is filled.
    /// `item.name` must come from `sanitizeFilename`. A save that throws leaves no new file behind.
    /// - Parameter id: names the new item, so a second try adds its files to it and makes no second item.
    func saveItem(_ item: NewItem, photos: [URL], pages: [URL] = [], existing: String? = nil, id: UUID = UUID(),
                  day: String = scanDay(), gear: GearModel) async throws -> SavedCapture {
        let items = await gear.items
        var item = item, known = items.first { $0.id == id.uuidString.lowercased() }
        if let existing {
            known = items.first { $0.name == existing }
            if known == nil { throw ScanError("\(existing) no longer exists. Choose another item.") }
        }
        item.name = try known?.name ?? Self.freeItemName(item.name, in: items)
        let stored = try storeItemFiles(item.name, photos: photos, pages: pages, day: day)
        func embeds(_ section: String) -> [String] { stored.filter { $0.section == section }.map { "![[\($0.path)]]" } }
        do {
            if let known {
                var values: [String: RecordValue] = [:]
                if known.location.isEmpty, !item.location.isEmpty { values["location"] = .text(item.location) }
                if known.container.isEmpty, !item.container.isEmpty { values["container"] = .text(item.container) }
                let text = stored.reduce(known.record.text) { VaultCapture.appending("![[\($1.path)]]", section: $1.section, to: $0) }
                try await gear.change([RecordChange(known.record, values: values, text: text.trimmingCharacters(in: .newlines) + "\n")])
            } else {
                try await gear.add(item, day: day, text: NewItem.text(photos: embeds("Photos"), documents: embeds("Documents")), id: id)
            }
        } catch {
            stored.map(\.path).forEach(removeStored)
            throw error
        }
        return SavedCapture(item: item.name, isNew: known == nil, files: stored.map(\.path))
    }

    /// Adds one photo to an item of the web app. It becomes the newest one, so the gallery shows it.
    func addPhoto(_ photo: URL, to item: GearItem, day: String = scanDay(), gear: GearModel) async throws -> SavedCapture {
        try await saveItem(NewItem(name: item.name, status: item.status, category: item.category), photos: [photo], existing: item.name, day: day, gear: gear)
    }

    private func storeItemFiles(_ name: String, photos: [URL], pages: [URL], day: String) throws -> [(path: String, section: String)] {
        guard !photos.isEmpty || !pages.isEmpty else { throw ScanError("There is no photo to save.") }
        let folder = "Atlas/Items/Assets/\(name)"
        // Prepare every file before the first change to the vault.
        return try Self.withWorkFolder { work in
            var sources: [(file: URL, section: String)] = []
            for (index, photo) in photos.enumerated() {
                let file = work.appendingPathComponent("\(index)", isDirectory: true).appendingPathComponent("\(name) \(day).jpg")
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try autoreleasepool {
                    try Self.writeStrippedJPEG(from: photo, to: file, number: index + 1)
                }
                sources.append((file, "Photos"))
            }
            if !pages.isEmpty {
                sources.append((try Self.writePDF(pages, to: work.appendingPathComponent("\(name) \(day) doc.pdf")), "Documents"))
            }
            var stored: [(path: String, section: String)] = []
            do {
                for source in sources {
                    stored.append(("\(folder)/\(try storeNew(source.file, named: source.file.lastPathComponent, in: folder))", source.section))
                }
            } catch {
                stored.map(\.path).forEach(removeStored)
                throw error
            }
            return stored
        }
    }

    /// Encode the pixels, not the source metadata. Only orientation belongs in the vault copy.
    private static func writeStrippedJPEG(from photo: URL, to file: URL, number: Int) throws {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(photo as CFURL, options),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            throw ScanError("Photo \(number) could not be read.")
        }
        let writeError = ScanError("Photo \(number) could not be written. Check the available storage.")
        guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw writeError }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var output: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        output[kCGImagePropertyOrientation] = properties?[kCGImagePropertyOrientation]
        CGImageDestinationAddImage(destination, image, output as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw writeError }
    }

    /// Stores the pages as one PDF where the vault keeps unsorted documents.
    func saveDocument(_ name: String, pages: [URL]) throws -> SavedCapture {
        try Self.withWorkFolder { work in
            let pdf = try Self.writePDF(pages, to: work.appendingPathComponent("\(name).pdf"))
            let path = "\(Self.documentInbox)/\(try storeNew(pdf, named: pdf.lastPathComponent, in: Self.documentInbox))"
            return SavedCapture(item: nil, isNew: true, files: [path])
        }
    }

    /// Checks the files of a save. The web app has answered for the item already. The caller may delete its own copy of the photos only after this.
    func verify(_ saved: SavedCapture) throws {
        try withAccess { root in
            for file in saved.files {
                let size = try root.appendingPathComponent(file).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0 else { throw ScanError("\(file) is empty after the save.") }
            }
        }
    }

    private static func withWorkFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        return try body(work)
    }

    private static func writePDF(_ pages: [URL], to file: URL) throws -> URL {
        guard !pages.isEmpty else { throw ScanError("The document has no pages.") }
        let pdf = PDFDocument()
        for (index, url) in pages.enumerated() {
            try autoreleasepool {
                guard let image = PhotoFile.image(at: url, maxPixels: pagePixels),
                      let page = PDFPage(image: image, options: [.compressionQuality: 0.8]) else {
                    throw ScanError("Page \(index + 1) of the document could not be read.")
                }
                pdf.insert(page, at: index)
            }
        }
        guard pdf.write(to: file) else { throw ScanError("The document could not be written.") }
        return file
    }
}

enum PhotoFile {
    /// An upright copy of a stored photo with its longer side at `maxPixels` or less. It does not load the full photo.
    static func image(at url: URL, maxPixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels, kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}
