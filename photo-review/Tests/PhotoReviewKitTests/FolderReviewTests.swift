import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision
import XCTest
@testable import PhotoReviewKit

@MainActor final class FolderReviewTests: XCTestCase {
    func testScansLooseFilesAndKeepsExactAndVisualEvidenceSeparate() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = folder.appending(path: "a.png")
        let b = folder.appending(path: "b.png")
        let variant = folder.appending(path: "variant.png")
        try write(image(road: false), to: a, label: "Original")
        try FileManager.default.copyItem(at: a, to: b)
        try write(image(road: false), to: variant, label: "Variant")
        try write(image(road: true), to: folder.appending(path: "unrelated.png"), label: "Control")
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "link.png"), withDestinationURL: a)
        let report = try await FolderReview.scan(folder)
        XCTAssertEqual(report.checked, 4)
        XCTAssertEqual(report.pairs.filter { $0.evidence == .sameBytes }.count, 1)
        XCTAssertEqual(report.pairs.filter { $0.evidence == .samePreview }.count, 2)
        XCTAssertEqual(report.pairs.count, 3)
        let indexed = try await FolderMediaIndexer.index(roots: [folder])
        let matches = indexed.index.findDuplicateGroups()
        XCTAssertEqual(matches.map(\.kind), [.exactDuplicate, .samePreview])
        XCTAssertEqual(matches.last?.entries.count, 3)
        let inputs = indexed.index.sortedEntries.map { entry in
            ReviewInput(shot: Shot(id: entry.filename, date: Date(timeIntervalSince1970: 100), kind: .photo, favorite: false, burst: nil,
                                   width: 180, height: 140, preview: nil), modified: nil)
        }
        let cache = ReviewFeatureCache(directory: folder.appending(path: "features"))
        let original = try image(road: false), control = try image(road: true)
        let library = await analyzeReview(inputs, cache: cache, preview: {
            $0.shot.id == "unrelated.png" ? control : original
        }, report: { _, _ in })
        let groups = groupShots(library)
        XCTAssertEqual(groups.map { $0.shots.map(\.id) }, [["a.png", "b.png", "variant.png"], ["unrelated.png"]])
        for order in ReviewOrder.allCases {
            let keys = rankedKeys(library.map(\.shot), order: order)
            let members = groups.map { $0.shots.map(\.id) }
            let first = reviewPage(count: keys.count, limit: 2, order: order, groups: members) { keys[$0] }
            let second = reviewPage(count: keys.count, limit: 2, after: try XCTUnwrap(first.next),
                                    order: order, groups: members) { keys[$0] }
            XCTAssertEqual(Set([first.ids, second.ids]), Set(members))
            XCTAssertNil(second.next)
        }
    }

    func testCursorKeepsCompanionsTogetherAndRejectsStaleInventory() {
        let names = ["a", "burst", "burst", "c", "d"]
        let first = FolderReview.batch(families: names, inventory: "v1", resume: nil, limit: 2)
        XCTAssertEqual(first.range, 0..<1)
        let resumed = FolderReview.batch(families: names, inventory: "v1", resume: first.next, limit: 2)
        XCTAssertEqual(resumed.range, 1..<3)
        XCTAssertFalse(resumed.restarted)
        let changed = FolderReview.batch(families: names, inventory: "v2", resume: resumed.next, limit: 2)
        XCTAssertTrue(changed.restarted)
        XCTAssertEqual(changed.range, first.range)
        XCTAssertEqual(FolderReview.familyName(URL(filePath: "/example/IMG_100.JPG.xmp")), "img_100")
    }

    func testSavesDecisionsLocallyAndReopensChangedCompanion() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let folder = root.appending(path: "media")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let one = folder.appending(path: "a.png"), two = folder.appending(path: "b.png")
        let sidecar = folder.appending(path: "a.png.xmp")
        try write(image(road: false), to: one, label: "Original")
        try FileManager.default.copyItem(at: one, to: two)
        try Data("first sidecar".utf8).write(to: sidecar)
        let first = try await FolderReview.scan(folder)
        let pair = try XCTUnwrap(first.pairs.first)
        XCTAssertEqual(pair.first.companions, ["a.png.xmp"])
        var progress = FolderReview.Progress()
        progress.cursor = first.cursor
        progress.reviewed.insert(pair.reviewKey)
        let state = root.appending(path: "state")
        try FolderReviewStore(directory: state).save(progress, for: folder)
        let loaded = try FolderReviewStore(directory: state).load(for: folder)
        XCTAssertEqual(loaded, progress)
        let resumed = try await FolderReview.scan(folder, resume: loaded.cursor)
        XCTAssertFalse(resumed.restarted)
        XCTAssertTrue(resumed.pairs.allSatisfy { loaded.reviewed.contains($0.reviewKey) })
        try Data("longer sidecar edit".utf8).write(to: sidecar)
        let changed = try await FolderReview.scan(folder, resume: loaded.cursor)
        XCTAssertTrue(changed.restarted)
        XCTAssertEqual(changed.pairs.count, 1)
        XCTAssertFalse(loaded.reviewed.contains(try XCTUnwrap(changed.pairs.first?.reviewKey)))
    }

    func testVideoAgreementNeedsEverySampleAndMoreThanSharedHorizon() async throws {
        let a = try await sample(image(road: false), luma: 80)
        let b = try await sample(image(road: true), luma: 125)
        let all = Array(repeating: a, count: 5)
        XCTAssertTrue(MediaFingerprint.videoAgreement(all, all))
        XCTAssertFalse(MediaFingerprint.videoAgreement(all, Array(all.dropLast()) + [b]))
        XCTAssertFalse(MediaFingerprint.videoAgreement(all, Array(all.dropLast())))
        XCTAssertFalse(MediaFingerprint.videoAgreement(all, Array(repeating: b, count: 5)))
        let altered = MediaFingerprint.Frame(feature: a.feature, hash: a.hash, luma: Data(repeating: 125, count: 32))
        XCTAssertFalse(MediaFingerprint.videoAgreement(all, Array(repeating: altered, count: 5)))
        let changedHash = MediaFingerprint.Frame(feature: a.feature, hash: a.hash ^ 0x1ff, luma: a.luma)
        XCTAssertFalse(MediaFingerprint.videoAgreement(all, Array(repeating: changedHash, count: 5)))
    }

    private func sample(_ image: CGImage, luma: UInt8) async throws -> MediaFingerprint.Frame {
        let feature = try await GenerateImageFeaturePrintRequest().perform(on: image)
        return .init(feature: feature, hash: try XCTUnwrap(MediaFingerprint.perceptualHash(of: image)),
                     luma: Data(repeating: luma, count: 32))
    }

    private func image(road: Bool) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 180, height: 140, bitsPerComponent: 8, bytesPerRow: 720,
                                               space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.1, green: 0.35, blue: 0.75, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 180, height: 140))
        context.setFillColor(red: road ? 0.12 : 0.85, green: road ? 0.18 : 0.74, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 180, height: 70))
        if road {
            context.setFillColor(gray: 0.9, alpha: 1)
            for i in 0..<6 { context.fill(CGRect(x: 12 + i * 30, y: 18 + i * 6, width: 8, height: 44)) }
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func write(_ image: CGImage, to url: URL, label: String) throws {
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: label]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }
}
