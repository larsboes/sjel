import Photos

enum PhotoAlbumWriter {
    static func create(_ plan: AlbumPlan) async throws {
        let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard access == .authorized || access == .limited else { throw AlbumPlanError.accessLost }

        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        let titles = (0..<collections.count).compactMap { collections.object(at: $0).localizedTitle }
        try plan.validateNoExistingTitles(titles)

        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = true
        options.includeAssetSourceTypes = .typeUserLibrary
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: plan.albums.flatMap(\.assetIDs), options: options)
        var byID: [String: PHAsset] = [:]
        for index in 0..<assets.count {
            let asset = assets.object(at: index)
            byID[asset.localIdentifier] = asset
        }
        let batches = try plan.albums.map { album in
            let ordered = album.assetIDs.compactMap { byID[$0] }
            guard ordered.count == album.assetIDs.count else { throw AlbumPlanError.assetUnavailable }
            return (title: album.title, assets: ordered)
        }

        // Submit one transaction only after all selections have been resolved.
        try await PHPhotoLibrary.shared().performChanges {
            for batch in batches {
                let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: batch.title)
                request.addAssets(batch.assets as NSArray)
            }
        }
    }
}
