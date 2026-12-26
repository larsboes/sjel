import CoreLocation
import Foundation
import Photos
import Synchronization

enum PhotoImportError: LocalizedError, Equatable {
    case emptySelection
    case invalidFileURL(String)
    case duplicateURL(String)
    case invalidAlbumTitle
    case accessDenied
    case missingFile(String)

    var errorDescription: String? {
        switch self {
        case .emptySelection:
            "Select at least one photo or video to import."
        case .invalidFileURL(let path):
            "Only local files can be imported into Photos (\(path))."
        case .duplicateURL(let name):
            "File appears more than once in the import plan (\(name))."
        case .invalidAlbumTitle:
            "Album names must be a single line without control characters."
        case .accessDenied:
            "Allow Photos access in System Settings → Privacy & Security → Photos before importing."
        case .missingFile(let name):
            "File is no longer available on disk (\(name))."
        }
    }
}

struct PhotoImportItem: Equatable, Hashable, Sendable {
    let url: URL
    let isVideo: Bool
    let creationDate: Date?
    let latitude: Double?
    let longitude: Double?

    init(
        url: URL,
        isVideo: Bool,
        creationDate: Date? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil
    ) {
        self.url = url.standardizedFileURL
        self.isVideo = isVideo
        self.creationDate = creationDate
        self.latitude = latitude
        self.longitude = longitude
    }

    var hasLocation: Bool {
        guard let latitude, let longitude else { return false }
        return (-90.0...90.0).contains(latitude) && (-180.0...180.0).contains(longitude)
    }
}

struct PhotoImportPlan: Equatable, Sendable {
    let items: [PhotoImportItem]
    let albumTitle: String?

    init(items: [PhotoImportItem], albumTitle: String? = nil) throws {
        guard !items.isEmpty else { throw PhotoImportError.emptySelection }
        var seen: Set<String> = []
        for item in items {
            guard item.url.isFileURL else {
                throw PhotoImportError.invalidFileURL(item.url.absoluteString)
            }
            guard seen.insert(item.url.path).inserted else {
                throw PhotoImportError.duplicateURL(item.url.lastPathComponent)
            }
        }
        if let rawAlbum = albumTitle {
            let trimmed = rawAlbum.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                self.albumTitle = nil
            } else {
                guard !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                    throw PhotoImportError.invalidAlbumTitle
                }
                self.albumTitle = trimmed
            }
        } else {
            self.albumTitle = nil
        }
        self.items = items
    }

    var videoCount: Int { items.count { $0.isVideo } }
    var photoCount: Int { items.count { !$0.isVideo } }
    var datedCount: Int { items.count { $0.creationDate != nil } }
    var geotaggedCount: Int { items.count { $0.hasLocation } }
}

struct PhotoImportResult: Equatable, Sendable {
    let importedAssetIDs: [String]
    let albumTitle: String?
    let createdNewAlbum: Bool
}

/// Non-destructive importer using `PHAssetCreationRequest`.
/// Copies selected local files into Apple Photos while preserving capture date and GPS location,
/// and optionally adds them to a named regular album. Source files on disk are never moved or deleted.
enum PhotoLibraryImporter {
    static func importPlan(_ plan: PhotoImportPlan) async throws -> PhotoImportResult {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw PhotoImportError.accessDenied
        }

        let fm = FileManager.default
        for item in plan.items {
            guard fm.fileExists(atPath: item.url.path) else {
                throw PhotoImportError.missingFile(item.url.lastPathComponent)
            }
        }

        var existingAlbum: PHAssetCollection?
        if let title = plan.albumTitle {
            let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            for index in 0..<collections.count {
                let candidate = collections.object(at: index)
                if let candidateTitle = candidate.localizedTitle,
                   candidateTitle.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
                    existingAlbum = candidate
                    break
                }
            }
        }

        let importedIDs = LockedBox<[String]>([])
        let createdNewAlbum = plan.albumTitle != nil && existingAlbum == nil

        try await PHPhotoLibrary.shared().performChanges {
            var placeholders: [PHObjectPlaceholder] = []
            for item in plan.items {
                let request = PHAssetCreationRequest.forAsset()
                let resourceOptions = PHAssetResourceCreationOptions()
                // Never move or delete the user's original local file.
                resourceOptions.shouldMoveFile = false
                request.addResource(with: item.isVideo ? .video : .photo, fileURL: item.url, options: resourceOptions)

                if let creationDate = item.creationDate {
                    request.creationDate = creationDate
                }
                if let lat = item.latitude, let lon = item.longitude, item.hasLocation {
                    request.location = CLLocation(latitude: lat, longitude: lon)
                }
                if let placeholder = request.placeholderForCreatedAsset {
                    placeholders.append(placeholder)
                }
            }

            if let title = plan.albumTitle, !placeholders.isEmpty {
                if let existingAlbum, let albumChange = PHAssetCollectionChangeRequest(for: existingAlbum) {
                    albumChange.addAssets(placeholders as NSArray)
                } else {
                    let albumCreate = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                    albumCreate.addAssets(placeholders as NSArray)
                }
            }

            importedIDs.set(placeholders.map(\.localIdentifier))
        }

        return PhotoImportResult(
            importedAssetIDs: importedIDs.get(),
            albumTitle: plan.albumTitle,
            createdNewAlbum: createdNewAlbum
        )
    }
}

private final class LockedBox<Value: Sendable>: Sendable {
    private let state: Mutex<Value>

    init(_ initial: Value) {
        self.state = Mutex(initial)
    }

    func set(_ newValue: Value) {
        state.withLock { $0 = newValue }
    }

    func get() -> Value {
        state.withLock { $0 }
    }
}
