import CoreGraphics
import Testing
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import Sjel

enum TripPhotoJournalTests {
    @Test static func main() throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: scratch) }
        let vault = scratch.appending(path: "Vault")
        let trips = vault.appending(path: "Atlas/Events/Trips")
        try fm.createDirectory(at: trips, withIntermediateDirectories: true)
        let planFile = trips.appending(path: "Fixture Trip.md")
        let planningText = "---\ntype: event\nkind: trip\ncalendar_time_zone: Asia/Tokyo\ndate_start: 2026-11-05T09:00\ndate_end: 2026-11-06\n---\n\n# Plan\nBook things here.\n"
        try planningText.write(to: planFile, atomically: true, encoding: .utf8)
        let catalog = try TripVaultNotes.plans(in: vault)
        #expect(catalog.map(\.title) == ["Fixture Trip"])
        let plan = catalog[0]
        let iso = ISO8601DateFormatter()
        #expect(plan.dates?.start == iso.date(from: "2026-11-04T15:00:00Z"))
        #expect(plan.dates?.end == iso.date(from: "2026-11-06T15:00:00Z")) // Inclusive through Nov 6, Tokyo.
        let draftRoot = scratch.appending(path: "App Support")
        let drafts = TripPhotoDraftStore(vault: vault, trip: plan, root: draftRoot)
        let emptyDraft = try drafts.load()
        #expect(emptyDraft == nil)
        var draft = TripPhotoDraft(dates: plan.dates)
        let firstSource = drafts.reviewFile(for: draft)
        let firstPick = TripPhotoDraft.Pick(id: "batch-one", label: "First batch")
        draft.toggle(firstPick)
        #expect(drafts.reviewFile(for: draft) == firstSource)
        draft.albumIDs = ["album-one", "album-two"]
        draft.toggle(.init(id: "batch-two", label: "Second batch"))
        try drafts.save(draft)
        let reopened = try TripPhotoDraftStore(vault: vault, trip: plan, root: draftRoot).load()
        #expect(reopened == draft && reopened?.picks.map(\.id) == ["batch-one", "batch-two"])
        #expect(drafts.reviewFile(for: draft) != firstSource)
        draft.albumIDs.reverse()
        #expect(drafts.reviewFile(for: draft) == reopened.map(drafts.reviewFile(for:)))
        draft.toggle(firstPick)
        #expect(draft.picks.count == 1)
        let otherVault = scratch.appending(path: "Other Vault")
        let isolatedDraft = try TripPhotoDraftStore(vault: otherVault, trip: plan, root: draftRoot).load()
        #expect(isolatedDraft == nil)

        let first = scratch.appending(path: "source.jpg")
        try createGeotaggedJPEG(first)
        let photoBytes = try Data(contentsOf: first)
        let duplicate = scratch.appending(path: "same-file-different-name.jpg")
        try fm.copyItem(at: first, to: duplicate)
        let location = TripPhotoInput.Location(latitude: 35.681, longitude: 139.766, altitude: 18, horizontalAccuracy: 5)
        let captured = iso.date(from: "2026-11-05T19:00:00Z")!
        let placesFolder = vault.appending(path: "Atlas/Places")
        try fm.createDirectory(at: placesFolder, withIntermediateDirectories: true)
        let placeNote = placesFolder.appending(path: "Tokyo Station.md")
        let placeText = "---\ntype: place\ncoordinates:\n  - '35.681'\n  - \"139.766\"\n---\n"
        try placeText.write(to: placeNote, atomically: true, encoding: .utf8)
        let unlinked = placesFolder.appending(path: "Across town.md")
        try "---\ntype: place\ncoordinates: [35.700, 139.766]\n---\n".write(to: unlinked, atomically: true, encoding: .utf8)
        let places = try TripVaultNotes.places(in: vault)
        #expect(places.count == 2)
        let nearby = TripPlace.suggestion(for: location, among: places)!
        #expect(nearby.link.wikiLink == "[[Atlas/Places/Tokyo Station|Tokyo Station]]", "\(nearby.link.wikiLink)")
        #expect(TripPlace.suggestion(for: location, among: [nearby, nearby]) == nil)
        #expect(TripPlace.suggestion(for: .init(latitude: 35.681, longitude: 139.766, altitude: nil, horizontalAccuracy: 350), among: places) == nil)
        func input(_ file: URL, name: String = "IMG_original.jpg", preview: URL? = nil,
                   motion: URL? = nil) -> TripPhotoInput {
            var originals = [TripPhotoInput.Original(url: file, name: name, role: "still", contentType: "public.jpeg")]
            if let motion {
                originals.append(.init(url: motion, name: "IMG_original.mov", role: "Live Photo video", contentType: "com.apple.quicktime-movie"))
            }
            return .init(originals: originals, displayPreview: preview, capturedAt: captured,
                         modifiedAt: captured.addingTimeInterval(34), location: location)
        }
        let initial = try TripPhotoJournalPlan(vaultRoot: vault, tripNote: planFile,
                                               photos: [input(first), input(duplicate, name: "another-name.jpg")])
        #expect(initial.noteURL.path.hasSuffix("Journal/Reflections/Fixture Trip — Trip Journal.md"))
        #expect(initial.tripLink == "[[Atlas/Events/Trips/Fixture Trip]]")
        #expect(initial.newEntries.count == 1 && initial.skippedDuplicates == 1)
        #expect(initial.gallery.contains("### 2026-11-06")) // Tokyo's next day.
        #expect(!fm.fileExists(atPath: initial.noteURL.path) && !fm.fileExists(atPath: initial.assetURL.path))
        try initial.save()

        let copied = initial.assetURL.appending(path: initial.newEntries[0].originals[0].file)
        let copiedBytes = try Data(contentsOf: copied)
        #expect(copiedBytes == photoBytes)
        let decoded = CGImageSourceCreateWithURL(copied as CFURL, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(decoded, 0, nil)! as NSDictionary
        #expect(props[kCGImagePropertyGPSDictionary] != nil && props[kCGImagePropertyExifDictionary] != nil)
        let manifestURL = initial.assetURL.appending(path: "trip-photos.json")
        let index = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as! [String: Any]
        let gps = (index["photos"] as! [[String: Any]])[0]["location"] as! [String: Double]
        #expect(gps["latitude"] == location.latitude && gps["longitude"] == location.longitude)
        let journal = try String(contentsOf: initial.noteURL, encoding: .utf8)
        #expect(journal.contains(initial.tripLink) && journal.contains(initial.gallery))
        #expect(!journal.contains(nearby.link.wikiLink))
        let rerun = try TripPhotoJournalPlan(vaultRoot: vault, tripNote: planFile, photos: [input(first)])
        #expect(rerun.newEntries.isEmpty && rerun.alreadyAttached == 1 && rerun.skippedDuplicates == 0)
        try rerun.save()
        let unchanged = try String(contentsOf: initial.noteURL, encoding: .utf8)
        #expect(unchanged == journal)

        // A Live Photo companion makes a different original asset even if the still is the same.
        let movie = scratch.appending(path: "motion.mov")
        try Data("fixture motion".utf8).write(to: movie)
        let live = input(first, name: "original.heic", preview: first, motion: movie)
        let staged = try TripPhotoJournalPlan(vaultRoot: vault, tripNote: planFile, photos: [live])
        #expect(staged.newEntries.count == 1 && staged.newEntries[0].originals.count == 2)
        #expect(staged.newEntries[0].displayFile.hasSuffix("-preview.jpg"))
        let edited = journal + "\n## Reflection\n\nMy own notes.\n"
        try edited.write(to: initial.noteURL, atomically: true, encoding: .utf8)
        expect(.changedSincePreview) { try staged.save() }
        let refreshed = try TripPhotoJournalPlan(vaultRoot: vault, tripNote: planFile, photos: [live])
        try refreshed.save(placeLinks: [refreshed.newEntries[0].id: nearby.link])
        let merged = try String(contentsOf: initial.noteURL, encoding: .utf8)
        #expect(merged.hasSuffix("## Reflection\n\nMy own notes.\n"))
        #expect(merged.components(separatedBy: "## Photos").count == 2)
        #expect(merged.contains("Original Live Photo video"))
        #expect(merged.components(separatedBy: nearby.link.wikiLink).count == 2)
        let linkedRerun = try TripPhotoJournalPlan(vaultRoot: vault, tripNote: planFile, photos: [live])
        #expect(linkedRerun.newEntries.isEmpty && linkedRerun.alreadyAttached == 1)
        let originalPlace = try String(contentsOf: placeNote, encoding: .utf8)
        #expect(originalPlace == placeText)
        let originalPlan = try String(contentsOf: planFile, encoding: .utf8)
        #expect(originalPlan == planningText)

        let undecodable = try TripPhotoJournalPlan(vaultRoot: vault, tripNote: planFile,
                                                   photos: [input(movie, name: "fixture.dng")])
        #expect(undecodable.newEntries.count == 1 && undecodable.gallery.contains(".dng|Original still]]"))
        try undecodable.save()
        let archived = undecodable.assetURL.appending(path: undecodable.newEntries[0].originals[0].file)
        let archivedBytes = try Data(contentsOf: archived)
        #expect(archivedBytes == Data("fixture motion".utf8))

        let beforeHandEdit = try String(contentsOf: initial.noteURL, encoding: .utf8)
        try beforeHandEdit.replacingOccurrences(of: "### 2026-11-06", with: "### Hand edited")
            .write(to: initial.noteURL, atomically: true, encoding: .utf8)
        expect(.conflictingJournal) {
            _ = try TripPhotoJournalPlan(vaultRoot: vault, tripNote: planFile, photos: [input(first)])
        }
        let outside = scratch.appending(path: "Outside.md")
        try planningText.write(to: outside, atomically: true, encoding: .utf8)
        expect(.invalidTrip) {
            _ = try TripPhotoJournalPlan(vaultRoot: vault, tripNote: outside, photos: [input(first)])
        }
        let alias = trips.appending(path: "Alias.md")
        try fm.createSymbolicLink(at: alias, withDestinationURL: planFile)
        expect(.unsafePath) {
            _ = try TripPhotoJournalPlan(vaultRoot: vault, tripNote: alias, photos: [input(first)])
        }
        let blocked = trips.appending(path: "Unsafe Trip.md")
        try planningText.write(to: blocked, atomically: true, encoding: .utf8)
        let linkedAssets = initial.assetURL.deletingLastPathComponent().appending(path: "Unsafe Trip — Trip Journal")
        try fm.createSymbolicLink(at: linkedAssets, withDestinationURL: scratch)
        expect(.unsafePath) {
            _ = try TripPhotoJournalPlan(vaultRoot: vault, tripNote: blocked, photos: [input(first)])
        }
        print("Passed trip discovery/dates, persisted shortlist, opt-in Place links, original/GPS preservation, deduplication and merge safety (temporary vault).")
    }

    private static func expect(_ error: TripPhotoJournalPlan.JournalError, _ run: () throws -> Void) {
        do { try run(); preconditionFailure("Expected \(error)") }
        catch let caught as TripPhotoJournalPlan.JournalError { #expect(caught == error, "Unexpected error: \(caught)") }
        catch { preconditionFailure("Unexpected error: \(error)") }
    }

    private static func createGeotaggedJPEG(_ file: URL) throws {
        let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.3, green: 0.6, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let dest = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        let metadata: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 36.1, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 140.1, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:11:05 18:50:00"]
        ]
        CGImageDestinationAddImage(dest, context.makeImage()!, metadata as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }
}
