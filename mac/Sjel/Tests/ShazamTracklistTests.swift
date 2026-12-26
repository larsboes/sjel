import Foundation
import Testing
@testable import Sjel

enum ShazamTracklistTests {
    @Test static func main() throws {
        typealias Sample = ShazamTracklist.Sample
        // Three samples of one song become one track that starts where the song began.
        let samples = [
            Sample(at: 30, artist: "A", title: "One", offset: 25),
            Sample(at: 60, artist: "A", title: "One", offset: 55),
            Sample(at: 90, artist: "B", title: "Two", offset: 10),
            // A sample that places the song before the previous track starts one second after it.
            Sample(at: 120, artist: "C", title: "Three", offset: 200),
            Sample(at: 3_700, artist: "", title: "Four", offset: 40),
        ]
        let tracks = ShazamTracklist.tracklist(from: samples)
        try expect(tracks.map(\.start) == [5, 80, 81, 3_660], "start times \(tracks.map(\.start))")
        try expect(ShazamTracklist.text(tracks) == "0:05 A - One\n1:20 B - Two\n1:21 C - Three\n1:01:00 Four",
                   "text \(ShazamTracklist.text(tracks))")
        try expect(ShazamTracklist.tracklist(from: []).isEmpty, "no samples")
        print("ShazamTracklist tests passed")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "ShazamTracklistTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
}
