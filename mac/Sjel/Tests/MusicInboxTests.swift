import Foundation
import Testing
@testable import Sjel

enum MusicInboxTests {
    /// Reads the real Music library. Run with `TEST_RUNNER_SJEL_MUSIC_LIVE=1`; set it to a Spotify link to also check a match.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SJEL_MUSIC_LIVE"] != nil))
    static func liveMusicLibrary() throws {
        let spotify = ProcessInfo.processInfo.environment["SJEL_MUSIC_LIVE"].flatMap { $0 == "1" ? nil : $0 }
        try live(spotify: spotify)
    }

    @Test static func main() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "music-inbox-tests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try fixtures(root)
    }

    static func fixtures(_ root: URL) throws {
        let id = "0VjIjW4GlUZAMYd2vXMi3b"
        let link = try MusicLink("https://open.spotify.com/intl-de/track/\(id)?si=discard")
        #expect(link == .spotify(URL(string: "https://open.spotify.com/track/\(id)")!, id: id))
        let video = try MusicLink("https://youtu.be/dQw4w9WgXcQ?si=discard")
        #expect(video.video?.absoluteString == "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        for bad in ["https://open.spotify.com/album/\(id)", "https://open.spotify.com.evil.test/track/\(id)",
                    "https://user@open.spotify.com/track/\(id)", "https://open.spotify.com/playlist/\(id)"] {
            expectFailure { _ = try MusicLink(bad) }
        }
        let p1 = "0000000000000001", p2 = "0000000000000002", t1 = "0000000000000010", t2 = "0000000000000020"
        let original = root.appending(path: "original.m4a")
        let edition = root.appending(path: "different.m4a")
        let other = root.appending(path: "new.m4a")
        try Data([1]).write(to: original)
        try Data([2]).write(to: edition)
        try Data([3]).write(to: other)
        let playlist = MusicPlaylist(id: p1, name: "Same name")
        let marker = MusicLink.marker(video.video!)
        let payload: [Any] = [
            [[p1, playlist.name], [p2, playlist.name]],
            [[t1, t2], ["Blinding Lights", "Blinding Lights"], ["The Weeknd", "The Weeknd"], ["After Hours", "A live album"], [200.4, 242.0], [marker, ""]],
            [original.path, edition.path]
        ]
        let snapshot = try MusicLibrary.decodeSnapshot(payload)
        #expect(Set(snapshot.playlists.map(\.id)) == [p1, p2])
        expectFailure { _ = try MusicLibrary.decodeSnapshot([payload[0], payload[1], [original.path]]) }
        let details = MusicDetails(title: "Blinding Lights", artist: "The Weeknd", album: "After Hours", duration: 200)
        #expect(!details.agreesInLength(with: snapshot.tracks[1].details))
        #expect(snapshot.matches(link: link, details: details, imports: root).verified == nil)
        #expect(snapshot.matches(link: link, details: details, imports: root).possible.count == 2)
        #expect(snapshot.matches(link: video, details: details).verified?.id == t1)
        let batch = root.appending(path: "verified")
        try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: false)
        try JSONEncoder().encode(["spotify:track:\(id)": original.path]).write(to: batch.appending(path: "Verified in Music.json"))
        #expect(snapshot.matches(link: link, details: details, imports: root).verified?.id == t1)
        let quoted = MusicLibrary.quote("a\"\\b\nc\r")
        #expect(quoted == #""a\"\\b\nc\r""#)

        let livePayload = try JSONSerialization.data(withJSONObject: ["result": payload])
        let duplicate = MusicLibrary { command, _ in
            if command.contains("trackColumns") { return livePayload }
            #expect(command.contains("file track id fileRef"))
            #expect(command.contains("if \"\(t1)\" is in beforeIDs then return \"already\""))
            #expect(command.contains(#"if queueID is "" then error "SJEL_UNKNOWN_QUEUE""#))
            #expect(command.contains(#"if queueID is "\#(p1)" then error "SJEL_ACTIVE_PLAYLIST""#))
            return Data(#"{"result":"already"}"#.utf8)
        }
        let result = try duplicate.importAudio(original, source: nil, to: playlist)
        #expect(result.outcome == .alreadyPresent && result.track.id == t1)
        let unknown = MusicLibrary { command, _ in
            if command.contains("trackColumns") { return livePayload }
            #expect(command.contains("add {audioFile} to lib"))
            return Data(#"{"result":"submitted"}"#.utf8)
        }
        do {
            _ = try unknown.importAudio(other, source: nil, to: playlist)
            preconditionFailure("Must not append an unverified import")
        } catch MusicInboxError.unverifiedImport { }
        let addedID = "0000000000000030"
        let changedPayload: [Any] = [payload[0],
            [[t1, t2, addedID], ["Blinding Lights", "Blinding Lights", "New audio"], ["The Weeknd", "The Weeknd", "Artist"],
             ["After Hours", "A live album", "Album"], [200.4, 242.0, 132.0], [marker, "", ""]],
            [original.path, edition.path, other.path]]
        let state = ImportFixture(before: livePayload, after: try JSONSerialization.data(withJSONObject: ["result": changedPayload]))
        let imported = try MusicLibrary(send: state.dispatch).importAudio(other, source: nil, to: playlist)
        #expect(imported.outcome == .imported && imported.track.id == addedID)
        let badID = MusicPlaylist(id: "unexpected", name: playlist.name)
        expectFailure { try duplicate.checkDestination(badID, operation: MediaOperation()) }
        print("Passed Music Inbox fixtures: validation, exact and ambiguous matches, playlist IDs, active queue guard, idempotency and verified/failed import readback.")
    }

    private static func live(spotify: String?) throws {
        let music = MusicLibrary()
        let snapshot = try music.snapshot()
        print("Live Music read: \(snapshot.playlists.count) editable playlists, \(snapshot.tracks.count) local file tracks.")
        if let raw = spotify {
            let link = try MusicLink(raw)
            let details = try link.inspect(helper: TestPaths.repo.appending(path: "music/music"),
                                           operation: MediaOperation())
            let matches = snapshot.matches(link: link, details: details)
            print("Reviewed \(details.title) · \(details.artist) · \(details.album) (\(details.durationLabel ?? "duration unknown")); verified local match: \(matches.verified != nil).")
        }
        for playlist in snapshot.playlists {
            do { try music.checkDestination(playlist, operation: MediaOperation()) }
            catch MusicInboxError.activePlaylist { print("Live playback guard left “\(playlist.name)” untouched.") }
            catch MusicInboxError.unknownPlaybackQueue {
                print("Live playback guard couldn’t identify the queue; no playlists were changed.")
                break
            }
        }
    }

    private final class ImportFixture: @unchecked Sendable {
        private let lock = NSLock()
        private let before: Data
        private let after: Data
        private var added = false

        init(before: Data, after: Data) { self.before = before; self.after = after }

        func dispatch(_ script: String, _: MediaOperation) throws -> Data {
            lock.withLock {
                if script.contains("trackColumns") { return added ? after : before }
                if script.contains("add {audioFile} to lib") {
                    #expect(!added)
                    added = true
                    return Data(#"{"result":"submitted"}"#.utf8)
                }
                #expect(added && script.contains("beforeIDs & {\"0000000000000030\"}"))
                return Data(#"{"result":"added"}"#.utf8)
            }
        }
    }

    private static func expectFailure(_ work: () throws -> Void) {
        do { try work(); preconditionFailure("Expected failure") }
        catch { }
    }
}
