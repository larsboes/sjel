import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PhotoReviewKit

final class FolderMediaIndexTests: XCTestCase {
    func testPersistentIndexSaveReloadAndIncrementalInvalidation() async throws {
        let root = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appending(path: "sjel-index-\(UUID().uuidString)")
        let subA = root.appending(path: "Day1")
        let subB = root.appending(path: "Day2/Nested")
        let blockedDir = root.appending(path: "Backups")
        let storeURL = root.appending(path: ".store/media-index.json")

        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: blockedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let imgA = subA.appending(path: "sunset.png")
        let imgB = subB.appending(path: "sunset-copy.png")
        let imgC = subB.appending(path: "road.png")
        let blockedImg = blockedDir.appending(path: "ignored.png")

        try writePNG(makeImage(variant: .sunset), to: imgA, description: "original")
        try FileManager.default.copyItem(at: imgA, to: imgB)
        try writePNG(makeImage(variant: .road), to: imgC, description: "road")
        try writePNG(makeImage(variant: .sunset), to: blockedImg, description: "ignored")
        try FileManager.default.createSymbolicLink(
            at: subA.appending(path: "symlink.png"),
            withDestinationURL: imgA
        )

        // First scan indexes all 3 valid files across subfolders and skips Backups + symlink.
        let first = try await FolderMediaIndexer.index(root: root, storeURL: storeURL)
        XCTAssertEqual(first.summary.totalFiles, 3)
        XCTAssertEqual(first.summary.newlyIndexed, 3)
        XCTAssertEqual(first.summary.reusedFromCache, 0)
        XCTAssertEqual(first.summary.prunedMissing, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storeURL.path))

        // Reload from disk and verify round-trip equality.
        let reloaded = try FolderMediaIndex.load(from: storeURL)
        XCTAssertEqual(reloaded.entries.count, 3)
        XCTAssertEqual(reloaded.entries[imgA.path]?.sha256, reloaded.entries[imgB.path]?.sha256)
        XCTAssertEqual(reloaded.entries[imgA.path]?.relativePath, "Day1/sunset.png")
        XCTAssertEqual(reloaded.entries[imgB.path]?.relativePath, "Day2/Nested/sunset-copy.png")

        // Second scan with no changes reuses every entry from cache.
        let second = try await FolderMediaIndexer.index(root: root, storeURL: storeURL)
        XCTAssertEqual(second.summary.totalFiles, 3)
        XCTAssertEqual(second.summary.reusedFromCache, 3)
        XCTAssertEqual(second.summary.newlyIndexed, 0)

        // Modify one file: only that file is re-indexed; the other two remain cached.
        let oldHashC = try XCTUnwrap(second.index.entries[imgC.path]?.sha256)
        try writePNG(makeImage(variant: .grid), to: imgC, description: "updated-longer-description")
        let third = try await FolderMediaIndexer.index(root: root, storeURL: storeURL)
        XCTAssertEqual(third.summary.totalFiles, 3)
        XCTAssertEqual(third.summary.reusedFromCache, 2)
        XCTAssertEqual(third.summary.newlyIndexed, 1)
        XCTAssertNotEqual(third.index.entries[imgC.path]?.sha256, oldHashC)

        // Delete one file: index prunes it cleanly.
        try FileManager.default.removeItem(at: imgB)
        let fourth = try await FolderMediaIndexer.index(root: root, storeURL: storeURL)
        XCTAssertEqual(fourth.summary.totalFiles, 2)
        XCTAssertEqual(fourth.summary.reusedFromCache, 2)
        XCTAssertEqual(fourth.summary.newlyIndexed, 0)
        XCTAssertEqual(fourth.summary.prunedMissing, 1)
        XCTAssertNil(fourth.index.entries[imgB.path])
    }

    func testCheckpointsBeforeCancellationAndRejectsStaleVersions() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appending(path: "index.json")
        for i in 0..<18 {
            try writePNG(makeImage(variant: .grid), to: root.appending(path: "\(i).png"), description: "\(i)")
        }
        let task = Task {
            try await FolderMediaIndexer.index(root: root, storeURL: store) { done, _ in
                if done == 8 {
                    XCTAssertEqual(try? FolderMediaIndex.load(from: store).entries.count, 8)
                }
                if done == 16 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled index returned a complete result")
        } catch is CancellationError {}
        XCTAssertEqual(try FolderMediaIndex.load(from: store).entries.count, 16)
        let resumed = try await FolderMediaIndexer.index(root: root, storeURL: store)
        XCTAssertEqual(resumed.summary.reusedFromCache, 16)
        XCTAssertEqual(resumed.summary.newlyIndexed, 2)

        var stale = resumed.index
        stale.version -= 1
        try stale.save(to: store)
        XCTAssertTrue(try FolderMediaIndex.load(from: store).entries.isEmpty)
        let rebuilt = try await FolderMediaIndexer.index(root: root, storeURL: store)
        XCTAssertEqual(rebuilt.summary.newlyIndexed, 18)
        stale.version = FolderMediaIndex.currentVersion + 1
        try stale.save(to: store)
        XCTAssertThrowsError(try FolderMediaIndex.load(from: store))
    }

    func testEXIFOffsetControlsClockMatchingAfterIndexReload() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appending(path: "index.json")
        for (name, zone) in [("local.jpg", nil), ("zoned.jpg", "+01:00")] {
            let url = root.appending(path: name)
            let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
            var exif = [kCGImagePropertyExifDateTimeOriginal: "2014:04:20 10:11:12"]
            exif[kCGImagePropertyExifOffsetTimeOriginal] = zone
            CGImageDestinationAddImage(dest, try makeImage(variant: .grid), [kCGImagePropertyExifDictionary: exif] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
        }
        _ = try await FolderMediaIndexer.index(root: root, storeURL: store)
        let entries = try FolderMediaIndex.load(from: store).sortedEntries
        XCTAssertEqual(entries.map(\.captureTimeZoneMissing), [true, false])
        for entry in entries {
            let date = try XCTUnwrap(entry.captureDate)
            let library = [LibraryMedia(id: "shifted", kind: .photo, captureDate: date.addingTimeInterval(-7200),
                                        pixelWidth: 160, pixelHeight: 120)]
            let result = DriveLibraryMatcher(library: library).match(entry)
            XCTAssertEqual(result.candidates.count, entry.filename == "local.jpg" ? 1 : 0)
        }
    }

    func testAudioAloneNeverMatchesVideos() {
        let videos = ["a", "b"].map { name in
            IndexedMediaEntry(path: name, relativePath: name, fileSize: 64, modifiedSeconds: 1,
                              sha256: name, kind: .video, duration: 10, audioKey: "pcm:silence")
        }
        let index = FolderMediaIndex(entries: Dictionary(uniqueKeysWithValues: videos.map { ($0.path, $0) }))
        XCTAssertTrue(index.findDuplicateGroups().isEmpty)
    }

    func testCrossFolderDuplicateAndSimilarityMatching() async throws {
        let root = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appending(path: "sjel-dupes-\(UUID().uuidString)")
        let folderA = root.appending(path: "CameraA")
        let folderB = root.appending(path: "CameraB")
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let exactA = folderA.appending(path: "shot1.png")
        let exactB = folderB.appending(path: "shot1-backup.png")
        let reencodedB = folderB.appending(path: "shot1-reencoded.png")
        let intraA1 = folderA.appending(path: "local1.png")
        let intraA2 = folderA.appending(path: "local2.png")

        try writePNG(makeImage(variant: .sunset), to: exactA, description: "alpha")
        try FileManager.default.copyItem(at: exactA, to: exactB)
        // Same pixels, different PNG metadata -> different file bytes, same visual preview hash.
        try writePNG(makeImage(variant: .sunset), to: reencodedB, description: "beta-different-metadata")
        try writePNG(makeImage(variant: .road), to: intraA1, description: "road")
        try FileManager.default.copyItem(at: intraA1, to: intraA2)

        let result = try await FolderMediaIndexer.index(roots: [root])
        let allGroups = result.index.findDuplicateGroups(crossFolderOnly: false)
        let crossGroups = result.index.findDuplicateGroups(crossFolderOnly: true)

        XCTAssertTrue(allGroups.contains { $0.kind == .exactDuplicate && $0.spansMultipleFolders })
        XCTAssertTrue(allGroups.contains { $0.kind == .exactDuplicate && !$0.spansMultipleFolders })
        XCTAssertTrue(allGroups.contains { $0.kind == .samePreview && $0.spansMultipleFolders })

        XCTAssertTrue(crossGroups.allSatisfy(\.spansMultipleFolders))
        XCTAssertFalse(crossGroups.contains { $0.entries.contains(where: { $0.path == intraA1.path }) })

        // Verify synthetic perceptual & video similarity grouping across folders.
        let analysis = await inspectPhoto(try makeImage(variant: .grid))
        let feature = try XCTUnwrap(analysis.print)
        func fingerprint(_ hashes: [UInt64], duration: Double? = nil) -> MediaFingerprint {
            .init(width: 400, height: 300, duration: duration, previewHash: nil,
                  frames: hashes.map { .init(feature: feature, hash: $0, luma: Data(repeating: 120, count: 32)) })
        }
        let synthIndex = FolderMediaIndex(entries: [
            "/a/p1.jpg": IndexedMediaEntry(
                path: "/a/p1.jpg", relativePath: "a/p1.jpg", fileSize: 1000, modifiedSeconds: 100,
                sha256: "h1", kind: .photo, fingerprint: fingerprint([0xAAAA_BBBB_CCCC_DDDD]), pixelWidth: 400, pixelHeight: 300
            ),
            "/b/p2.jpg": IndexedMediaEntry(
                path: "/b/p2.jpg", relativePath: "b/p2.jpg", fileSize: 1050, modifiedSeconds: 101,
                sha256: "h2", kind: .photo, fingerprint: fingerprint([0xAAAA_BBBB_CCCC_DDDF]), pixelWidth: 400, pixelHeight: 300
            ),
            "/a/v1.mov": IndexedMediaEntry(
                path: "/a/v1.mov", relativePath: "a/v1.mov", fileSize: 5000, modifiedSeconds: 200,
                sha256: "vh1", kind: .video, duration: 12.0,
                fingerprint: fingerprint([0x1111, 0x2222, 0x3333, 0x4444, 0x5555], duration: 12.0), audioKey: "pcm:abc"
            ),
            "/b/v2.mp4": IndexedMediaEntry(
                path: "/b/v2.mp4", relativePath: "b/v2.mp4", fileSize: 4200, modifiedSeconds: 205,
                sha256: "vh2", kind: .video, duration: 12.1,
                fingerprint: fingerprint([0x1110, 0x2222, 0x3331, 0x4444, 0x5555], duration: 12.1), audioKey: "pcm:abc"
            )
        ])
        let synthGroups = synthIndex.findDuplicateGroups(crossFolderOnly: true)
        XCTAssertEqual(synthGroups.count, 2)
        XCTAssertEqual(Set(synthGroups.map(\.kind)), [.similarVisual, .similarVideo])
    }

    func testVideoEventClusteringByDayTimeGapAndGPS() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
        }

        let hamburg = GeoCoordinate(latitude: 53.5511, longitude: 9.9937)
        let hamburgNearby = GeoCoordinate(latitude: 53.5530, longitude: 9.9980) // ~350 m away
        let berlin = GeoCoordinate(latitude: 52.5200, longitude: 13.4050) // ~255 km away

        let entries: [IndexedMediaEntry] = [
            // Morning event in Hamburg: two videos + one still (no GPS on middle clip shouldn't split).
            IndexedMediaEntry(
                path: "/clips/day1_a.mov", relativePath: "day1_a.mov", fileSize: 1000, modifiedSeconds: 1,
                sha256: "1", kind: .video, duration: 15.0, captureDate: utc(2026, 7, 10, 9, 0), location: hamburg
            ),
            IndexedMediaEntry(
                path: "/clips/day1_photo.jpg", relativePath: "day1_photo.jpg", fileSize: 300, modifiedSeconds: 2,
                sha256: "2", kind: .photo, captureDate: utc(2026, 7, 10, 9, 10), location: hamburg
            ),
            IndexedMediaEntry(
                path: "/clips/day1_b.mov", relativePath: "day1_b.mov", fileSize: 2000, modifiedSeconds: 3,
                sha256: "3", kind: .video, duration: 25.0, captureDate: utc(2026, 7, 10, 9, 25), location: nil
            ),
            IndexedMediaEntry(
                path: "/clips/day1_c.mov", relativePath: "day1_c.mov", fileSize: 1500, modifiedSeconds: 4,
                sha256: "4", kind: .video, duration: 10.0, captureDate: utc(2026, 7, 10, 10, 0), location: hamburgNearby
            ),
            // Same afternoon (within 4h gap) but moved to Berlin -> GPS split!
            IndexedMediaEntry(
                path: "/clips/day1_berlin.mov", relativePath: "day1_berlin.mov", fileSize: 4000, modifiedSeconds: 5,
                sha256: "5", kind: .video, duration: 30.0, captureDate: utc(2026, 7, 10, 12, 30), location: berlin
            ),
            // Next day morning in Berlin -> calendar day split when splitAcrossCalendarDays == true.
            IndexedMediaEntry(
                path: "/clips/day2_berlin.mov", relativePath: "day2_berlin.mov", fileSize: 3500, modifiedSeconds: 6,
                sha256: "6", kind: .video, duration: 20.0, captureDate: utc(2026, 7, 11, 10, 0), location: berlin
            )
        ]

        // Default: videos only, 4h gap, split across calendar days, 5km GPS threshold.
        let videoClusters = clusterMediaEvents(
            entries,
            options: MediaEventClusteringOptions(
                includeStills: false,
                maxTimeGapSeconds: 4 * 3600,
                splitAcrossCalendarDays: true,
                maxLocationGapMeters: 5_000,
                calendar: calendar
            )
        )
        XCTAssertEqual(videoClusters.count, 3)
        // Newest first: Day 2 Berlin, Day 1 Berlin, Day 1 Hamburg.
        XCTAssertEqual(videoClusters[0].entries.map(\.filename), ["day2_berlin.mov"])
        XCTAssertEqual(videoClusters[1].entries.map(\.filename), ["day1_berlin.mov"])
        XCTAssertEqual(videoClusters[2].entries.map(\.filename), ["day1_a.mov", "day1_b.mov", "day1_c.mov"])
        XCTAssertEqual(videoClusters[2].videoCount, 3)
        XCTAssertEqual(videoClusters[2].photoCount, 0)
        XCTAssertEqual(videoClusters[2].totalVideoDuration, 50.0, accuracy: 0.01)
        XCTAssertEqual(videoClusters[2].totalBytes, 4500)
        XCTAssertNotNil(videoClusters[2].centerLocation)

        // Include stills: Day 1 Hamburg now has 3 videos + 1 photo.
        let mixedClusters = clusterMediaEvents(
            entries,
            options: MediaEventClusteringOptions(
                includeStills: true,
                maxTimeGapSeconds: 4 * 3600,
                splitAcrossCalendarDays: true,
                maxLocationGapMeters: 5_000,
                calendar: calendar
            )
        )
        XCTAssertEqual(mixedClusters.count, 3)
        XCTAssertEqual(mixedClusters[2].photoCount, 1)
        XCTAssertEqual(mixedClusters[2].videoCount, 3)

        // Multi-day trip mode (36h gap, no day split, no GPS split): collapses all videos into one trip cluster.
        let tripClusters = clusterMediaEvents(
            entries,
            options: MediaEventClusteringOptions(
                includeStills: false,
                maxTimeGapSeconds: 36 * 3600,
                splitAcrossCalendarDays: false,
                maxLocationGapMeters: nil,
                calendar: calendar
            )
        )
        XCTAssertEqual(tripClusters.count, 1)
        XCTAssertEqual(tripClusters[0].videoCount, 5)
        XCTAssertEqual(tripClusters[0].suggestedAlbumTitle, "Trip 2026-07-10 to 2026-07-11")
    }

    func testISO6709AndGeoDistanceParsing() throws {
        let coord = try XCTUnwrap(GeoCoordinate.parseISO6709("+53.5511+009.9937+010.00/"))
        XCTAssertEqual(coord.latitude, 53.5511, accuracy: 0.0001)
        XCTAssertEqual(coord.longitude, 9.9937, accuracy: 0.0001)

        let negative = try XCTUnwrap(GeoCoordinate.parseISO6709("-33.8688+151.2093/"))
        XCTAssertEqual(negative.latitude, -33.8688, accuracy: 0.0001)
        XCTAssertEqual(negative.longitude, 151.2093, accuracy: 0.0001)

        XCTAssertNil(GeoCoordinate.parseISO6709("not-a-location"))
        XCTAssertEqual(coord.distanceMeters(to: coord), 0, accuracy: 0.001)
        let berlin = GeoCoordinate(latitude: 52.5200, longitude: 13.4050)
        XCTAssertGreaterThan(coord.distanceMeters(to: berlin), 200_000)
    }

    // MARK: - Helpers

    private enum ImageVariant { case sunset, road, grid }

    private func makeImage(variant: ImageVariant) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 160,
            height: 120,
            bitsPerComponent: 8,
            bytesPerRow: 160 * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        switch variant {
        case .sunset:
            context.setFillColor(red: 0.9, green: 0.45, blue: 0.2, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
            context.setFillColor(red: 0.15, green: 0.2, blue: 0.4, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 55))
        case .road:
            context.setFillColor(red: 0.1, green: 0.35, blue: 0.75, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
            context.setFillColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1)
            context.fill(CGRect(x: 40, y: 0, width: 80, height: 80))
            context.setFillColor(gray: 0.95, alpha: 1)
            for i in 0..<5 { context.fill(CGRect(x: 76, y: 8 + i * 16, width: 8, height: 10)) }
        case .grid:
            context.setFillColor(gray: 0.95, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
            context.setFillColor(red: 0.1, green: 0.6, blue: 0.3, alpha: 1)
            for x in stride(from: 0, to: 160, by: 20) {
                for y in stride(from: 0, to: 120, by: 20) where ((x + y) / 20).isMultiple(of: 2) {
                    context.fill(CGRect(x: x, y: y, width: 20, height: 20))
                }
            }
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func writePNG(_ image: CGImage, to url: URL, description: String) throws {
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(
            dest,
            image,
            [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: description]] as CFDictionary
        )
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }
}
