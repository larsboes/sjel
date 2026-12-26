import Foundation
import Testing
@testable import Sjel

enum RoomMediaTests {
    @Test static func main() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SjelTests-\(UUID())")
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        try rooms(in: root)
        try media(in: root)
    }

    private static func rooms(in root: URL) throws {
        let files = FileManager.default
        let vault = root.appending(path: "Test Vault")
        let property = vault.appending(path: "Areas/Housing/Test & Loft")
        let scans = property.appending(path: "Scans")
        let older = scans.appending(path: "2026-10-02_0930")
        let recent = scans.appending(path: "2026-11-03_1630")
        let outside = root.appending(path: "Out of scope")
        for directory in [older, recent, outside] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data().write(to: property.appending(path: "Test & Loft.md"))
        let summary = Data(#"{"walls":[{},{}],"doors":[{}],"windows":[],"objects":[{},{},{}]}"#.utf8)
        try summary.write(to: recent.appending(path: "room.json"))
        try Data([1, 2, 3]).write(to: recent.appending(path: "room.usdz"))
        try summary.write(to: outside.appending(path: "room.json"))
        try files.createSymbolicLink(at: older.appending(path: "room.json"), withDestinationURL: outside.appending(path: "room.json"))
        try files.createSymbolicLink(at: scans.appending(path: "2026-12-01_1200"), withDestinationURL: outside)

        let result = try RoomCatalog.read(scans, vault: vault)
        #expect(result.scans.map(\.stamp) == ["2026-11-03_1630", "2026-10-02_0930"])
        #expect(result.scans[0].summary?.walls == 2 && result.scans[0].summary?.doors == 1)
        #expect(result.scans[0].summary?.windows == 0 && result.scans[0].summary?.objects == 3)
        #expect(result.scans[0].model?.lastPathComponent == "room.usdz")
        #expect(result.scans[1].summary == nil && result.scans[1].model == nil)
        let noteItems = URLComponents(url: result.noteURL!, resolvingAgainstBaseURL: false)?.queryItems
        #expect(noteItems?.first(where: { $0.name == "file" })?.value == "Areas/Housing/Test & Loft/Test & Loft.md")
        let alias = vault.appending(path: "Areas/Housing/Alias")
        try files.createDirectory(at: alias, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: alias.appending(path: "Scans"), withDestinationURL: outside)
        expectFailure { _ = try RoomCatalog.read(alias.appending(path: "Scans"), vault: vault) }
        expectFailure { _ = try RoomCatalog.read(outside, vault: vault) }
        let before = try Data(contentsOf: recent.appending(path: "room.json"))
        #expect(before == summary)
        print("Passed Rooms fixtures: dated scans, counts, note links, missing files and symlink rejection.")
    }

    private static func media(in root: URL) throws {
        let files = FileManager.default
        let linked = try MediaPlan(kind: .video, input: .link("https://youtu.be/dQw4w9WgXcQ?si=ignored"),
                                   destination: root, name: "Review clip")
        #expect(linked.source.absoluteString == "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        #expect(linked.output.lastPathComponent == "Review clip.mp4")
        for link in ["https://www.youtube.com/playlist?list=example", "https://youtube.com.evil.test/watch?v=dQw4w9WgXcQ",
                     "https://user@www.youtube.com/watch?v=dQw4w9WgXcQ", "http://youtu.be/dQw4w9WgXcQ"] {
            expectFailure { _ = try MediaPlan.singleVideoURL(link) }
        }
        let reel = try VideoLink("https://www.instagram.com/reel/Dg0fKYGNkko/?jplx=dGd4Zm40MG9wczFx")
        #expect(reel.url.absoluteString == "https://www.instagram.com/reel/Dg0fKYGNkko/")
        #expect(reel.name == "instagram-Dg0fKYGNkko" && reel.site == .instagram)
        let withAccount = try VideoLink("https://instagram.com/someone/reels/Dg0fKYGNkko")
        #expect(withAccount.url == reel.url)
        let tv = try VideoLink("https://www.instagram.com/tv/Dg0fKYGNkko/")
        #expect(tv.url.absoluteString == "https://www.instagram.com/p/Dg0fKYGNkko/")
        let youtube = try VideoLink("https://youtu.be/dQw4w9WgXcQ")
        #expect(youtube.name == "youtube-dQw4w9WgXcQ" && youtube.site == .youtube)
        for link in ["https://www.instagram.com/someone/", "https://instagram.com.evil.test/reel/Dg0fKYGNkko/",
                     "http://www.instagram.com/reel/Dg0fKYGNkko/", "https://www.instagram.com/stories/someone/123/"] {
            expectFailure { _ = try VideoLink(link) }
        }
        // Audio stays YouTube-only: the Music helper owns that path.
        expectFailure { _ = try MediaPlan(kind: .audio, input: .link(reel.url.absoluteString), destination: root,
                                          name: "x", title: "x") }
        expectFailure { try MediaPlan.checkFileArea(SjelPaths.vault) }
        expectFailure { try MediaPlan.checkFileArea(root.appending(path: "Dummy.photoslibrary")) }
        let clip = root.appending(path: "fixture.mp4")
        // The local-video path copies bytes; it does not re-encode the source.
        let bytes = Data([0, 1, 2, 3])
        try bytes.write(to: clip)
        expectFailure { _ = try MediaPlan(kind: .video, input: .file(clip), destination: root, name: "../bad") }
        let local = try MediaPlan(kind: .video, input: .file(clip), destination: root, name: "Local copy")
        let copied = try MediaWorker.save(local, musicScript: nil, operation: MediaOperation())
        let result = try Data(contentsOf: copied)
        #expect(result == bytes)
        expectFailure { _ = try MediaWorker.save(local, musicScript: nil, operation: MediaOperation()) }
        let cancelledPlan = try MediaPlan(kind: .video, input: .file(clip), destination: root, name: "Cancelled")
        let cancelled = MediaOperation()
        cancelled.cancel()
        expectFailure { _ = try MediaWorker.save(cancelledPlan, musicScript: nil, operation: cancelled) }
        #expect(!files.fileExists(atPath: cancelledPlan.output.path))
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["3"]
        let activeJob = MediaOperation()
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(150)) { activeJob.cancel() }
        expectFailure { _ = try activeJob.run(sleeper) }
        #expect(!sleeper.isRunning)
        print("Passed Media fixtures: link normalization, protected paths, copy, cancellation and no overwrites.")

        let tools = ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(fileURLWithPath: $0) }
        if let bin = tools.first(where: { directory in
            ["ffmpeg", "ffprobe"].allSatisfy { files.isExecutableFile(atPath: directory.appending(path: $0).path) }
        }) {
            let wav = root.appending(path: "tone.wav")
            _ = try run(bin.appending(path: "ffmpeg"), ["-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=0.25", wav.path])
            let plan = try MediaPlan(kind: .audio, input: .file(wav), destination: root, name: "Prepared tone",
                                     title: "Fixture title", artist: "Fixture artist", album: "Fixture album")
            let saved = try MediaWorker.save(plan, musicScript: TestPaths.repo.appending(path: "music/music"), operation: MediaOperation())
            let tags = try run(bin.appending(path: "ffprobe"), ["-v", "error", "-show_entries", "format_tags=title,artist,album",
                                                              "-of", "default=noprint_wrappers=1", saved.path])
            #expect(tags.contains("Fixture title") && tags.contains("Fixture artist") && tags.contains("Fixture album"))
            #expect(saved.lastPathComponent == "Prepared tone.m4a")
            let contents = try files.contentsOfDirectory(atPath: root.path)
            #expect(!contents.contains { $0.hasPrefix(".sjel-media-") })
            print("Passed local audio integration: existing music helper and FFmpeg wrote and tagged M4A (offline).")
        } else {
            print("Skipped local audio integration: FFmpeg tools or music helper unavailable.")
        }
    }

    private static func run(_ executable: URL, _ arguments: [String]) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        try process.run()
        let stdout = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return String(decoding: stdout, as: UTF8.self)
    }

    private static func expectFailure(_ work: () throws -> Void) {
        do { try work(); preconditionFailure("Expected validation to fail") }
        catch { }
    }
}
