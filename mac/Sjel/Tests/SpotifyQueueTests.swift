import Foundation
import Testing
@testable import Sjel

struct SpotifyQueueTests {
    @Test static func batchBanner() throws {
        func batch(_ state: String, requested: Int = 3, goal: Int = 5) throws -> MusicBatch {
            let data = Data("""
            {"status":"\(state)", "pid":42, "batch_playlist":"Mix", "batch_total":\(goal),
             "requested":\(requested), "message":"Check Music", "imported_today":30}
            """.utf8)
            return try MusicTool.decode(MusicBatch.self, from: data)
        }
        let active = try batch("running")
        #expect(active.imported == 2 && active.batchPlaylist == "Mix")
        #expect(active.phase(observedRun: false, alive: { $0 == 42 }) == .running)
        #expect(active.phase(observedRun: false, alive: { _ in false }) == .attention("Worker stopped. Check the queue."))
        for state in ["blocked", "daily_limit", "interrupted", "done"] {
            let stopped = try batch(state)
            #expect(stopped.phase(observedRun: true) == .attention("Check Music"))
        }
        let finished = try batch("idle", requested: 0)
        #expect(finished.phase(observedRun: true) == .complete)
        #expect(finished.phase(observedRun: false) == nil)
        let cancelled = try batch("idle", requested: 0, goal: 0)
        #expect(cancelled.phase(observedRun: true) == nil)
    }

    @Test static func main() throws {
        let response = Data("""
        {
          "status": "blocked",
          "requested": 1,
          "current": null,
          "message": "Music did not finish adding the track to a playlist.",
          "imported": 3,
          "total": 8,
          "imported_today": 1,
          "daily_limit": 40,
          "queue_name": "Mix",
          "queue_names": ["Mix", "Ranked"],
          "next_count": 0,
          "can_switch": false,
          "no_source_count": 0,
          "review_count": 2,
          "worker_running": false,
          "pending": {"title": "Example", "file_verified": true},
          "recent": [{"artist": "Artist", "title": "Song", "status": "review_edition"}]
        }
        """.utf8)
        let status = try MusicTool.decode(SpotifyQueueStatus.self, from: response)
        #expect(status.status == "blocked" && status.importedToday == 1)
        #expect(status.queueNames == ["Mix", "Ranked"] && status.queueName == "Mix")
        #expect(!status.canSwitch && status.nextCount == 0)
        #expect(status.reviewCount == 2 && status.recent.first?.status == "review_edition")
        #expect(status.pending?.title == "Example" && status.pending?.fileVerified == true)
        let progress = Data("Preparing cuts…\n[\"Techno\"]\n".utf8)
        let styles = try MusicTool.decodeLast([String].self, from: progress)
        #expect(styles == ["Techno"])
        print("Spotify queue: multiline status, pending import, and DJ set final-line decode passed")
    }
}
