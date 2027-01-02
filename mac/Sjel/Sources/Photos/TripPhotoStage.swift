import ImageIO
import Photos
import UniformTypeIdentifiers

/// Owns a private, temporary copy of the selected originals. Previewing never writes to the vault.
final class TripPhotoStage: Sendable {
    struct Issue: Identifiable, Sendable {
        let id: String
        let reason: String
        var needsDownload = false
    }

    let plan: TripPhotoJournalPlan
    let issues: [Issue]
    let places: [String: TripPlaceLink]
    let placesUnavailable: Bool
    private let folder: URL

    private init(plan: TripPhotoJournalPlan, folder: URL, issues: [Issue], places: [TripPlace]?) {
        self.plan = plan
        self.folder = folder
        self.issues = issues
        self.placesUnavailable = places == nil
        self.places = Dictionary(uniqueKeysWithValues: plan.newEntries.compactMap { entry in
            guard let location = entry.location, let places,
                  let place = TripPlace.suggestion(for: location, among: places) else { return nil }
            return (entry.id, place.link)
        })
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    static func prepare(ids: [String], tripNote: URL, vaultRoot: URL, allowDownloads: Bool,
                        report: @MainActor @Sendable (Int, Int) -> Void) async throws -> TripPhotoStage {
        // Validate the journal before requesting any iCloud originals.
        _ = try TripPhotoJournalPlan(vaultRoot: vaultRoot, tripNote: tripNote, photos: [])
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "sjel-trip-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard access == .authorized || access == .limited else { throw AlbumPlanError.accessLost }
            let options = PHFetchOptions()
            options.includeHiddenAssets = false
            options.includeAllBurstAssets = true
            options.includeAssetSourceTypes = .typeUserLibrary
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options)
            var available: [String: PHAsset] = [:]
            assets.enumerateObjects { asset, _, _ in available[asset.localIdentifier] = asset }
            var issues: [Issue] = []
            var photos: [TripPhotoInput] = []
            for (index, id) in ids.enumerated() {
                try Task.checkCancellation()
                await report(index, ids.count)
                guard let asset = available[id] else {
                    issues.append(.init(id: id, reason: "Not found with the current Photos access."))
                    continue
                }
                let directory = folder.appending(path: String(index), directoryHint: .isDirectory)
                try fm.createDirectory(at: directory, withIntermediateDirectories: false)
                do {
                    photos.append(try await stage(asset, in: directory, allowDownloads: allowDownloads))
                } catch {
                    let download = !allowDownloads && (error as? PHPhotosError)?.code == .networkAccessRequired
                    issues.append(.init(id: id, reason: download ? "Original needs an iCloud download." : error.localizedDescription,
                                        needsDownload: download))
                }
            }
            try Task.checkCancellation()
            await report(ids.count, ids.count)
            let plan = try TripPhotoJournalPlan(vaultRoot: vaultRoot, tripNote: tripNote, photos: photos)
            let places = plan.newEntries.contains { $0.location != nil } ? try? await TripPlace.all(in: SjelPaths.records) : []
            return TripPhotoStage(plan: plan, folder: folder, issues: issues, places: places)
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    private static func stage(_ asset: PHAsset, in directory: URL, allowDownloads: Bool) async throws -> TripPhotoInput {
        let resources = PHAssetResource.assetResources(for: asset)
        guard asset.mediaType == .image, let primary = resources.first(where: { $0.type == .photo }) else {
            throw TripPhotoJournalPlan.JournalError.missingOriginal
        }
        let companions = resources.filter { $0.type == .alternatePhoto || $0.type == .pairedVideo }.sorted {
            let lhsName = $0.filename ?? ""
            let rhsName = $1.filename ?? ""
            return $0.type == $1.type ? lhsName < rhsName : $0.type.rawValue < $1.type.rawValue
        }
        let request = PHAssetResourceRequestOptions()
        request.isNetworkAccessAllowed = allowDownloads
        var originals: [TripPhotoInput.Original] = []
        for (index, resource) in ([primary] + companions).enumerated() {
            try Task.checkCancellation()
            let file = directory.appending(path: "resource-\(index)")
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: request)
            let role = switch resource.type {
            case .pairedVideo: "Live Photo video"
            case .alternatePhoto: "alternate still"
            default: "still"
            }
            let contentType = resource.contentType.identifier
            originals.append(.init(url: file, name: resource.filename ?? "photo-\(index)", role: role, contentType: contentType))
        }
        var preview: URL?
        if !TripPhotoJournalPlan.canEmbed(primary.filename ?? "") {
            let jpeg = directory.appending(path: "preview.jpg")
            // An unreadable display format must not block a valid original from being archived.
            if (try? writePreview(from: originals[0].url, to: jpeg)) != nil { preview = jpeg }
        }
        let location = asset.location.map {
            TripPhotoInput.Location(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude,
                                    altitude: $0.verticalAccuracy >= 0 ? $0.altitude : nil,
                                    horizontalAccuracy: $0.horizontalAccuracy >= 0 ? $0.horizontalAccuracy : nil)
        }
        return TripPhotoInput(originals: originals, displayPreview: preview, capturedAt: asset.creationDate,
                              modifiedAt: asset.modificationDate, location: location)
    }

    private static func writePreview(from source: URL, to destination: URL) throws {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 1800]
        guard let images = CGImageSourceCreateWithURL(source as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(images, 0, options as CFDictionary),
              let jpeg = CGImageDestinationCreateWithURL(destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(jpeg, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(jpeg) else { throw CocoaError(.fileWriteUnknown) }
    }
}
