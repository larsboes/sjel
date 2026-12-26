import Foundation

enum MusicLink: Equatable, Sendable {
    case youtube(URL), spotify(URL, id: String)

    init(_ text: String) throws {
        if let video = try? MediaPlan.singleVideoURL(text) {
            self = .youtube(video)
            return
        }
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", parts.host?.lowercased() == "open.spotify.com",
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443 else {
            throw MusicInboxError.invalidLink
        }
        var path = parts.path.split(separator: "/")
        if path.first?.wholeMatch(of: /intl-[a-z]{2}/) != nil { path.removeFirst() }
        guard path.count == 2, path[0] == "track", path[1].wholeMatch(of: /[A-Za-z0-9]{22}/) != nil,
              let canonical = URL(string: "https://open.spotify.com/track/\(path[1])") else {
            throw MusicInboxError.invalidLink
        }
        self = .spotify(canonical, id: String(path[1]))
    }

    var video: URL? {
        if case .youtube(let url) = self { return url }
        return nil
    }

    static func marker(_ url: URL) -> String { "Smiverk source: \(url.absoluteString)" }

    func inspect(helper: URL?, operation: MediaOperation) throws -> MusicDetails {
        guard let helper else { throw MediaError.missingTool("Music helper") }
        let action: String
        let url: URL
        switch self {
        case .youtube(let video): (action, url) = ("probe", video)
        case .spotify(let track, _): (action, url) = ("spotify-track", track)
        }
        let python = try MediaWorker.tool("python3", directories: ["/usr/bin"])
        let data = try MediaWorker.capture(python, ["-I", helper.path, action, url.absoluteString], operation: operation)
        let response = try JSONDecoder().decode(LinkMetadata.self, from: data)
        let title = response.track.flatMap { $0.isEmpty ? nil : $0 } ?? response.title
        let result = MusicDetails(title: Self.oneLine(title), artist: Self.oneLine(response.artist),
                                  album: Self.oneLine(response.album), duration: response.duration)
        guard !result.title.isEmpty else { throw MusicInboxError.noMetadata }
        return result
    }

    private static func oneLine(_ value: String) -> String {
        String(value.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160))
    }

    private struct LinkMetadata: Decodable {
        let title: String
        let track: String?
        let artist: String
        let album: String
        let duration: Double
    }
}

struct MusicDetails: Equatable, Sendable {
    var title: String
    var artist: String
    var album: String
    let duration: Double

    static let editionTolerance: Double = 3

    var durationLabel: String? {
        guard duration.isFinite, duration > 0, duration < Double(Int32.max) else { return nil }
        let seconds = Int(duration.rounded())
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }

    func agreesInLength(with other: MusicDetails) -> Bool {
        duration <= 0 || other.duration <= 0 || abs(duration - other.duration) <= Self.editionTolerance
    }
}

enum MusicInboxError: LocalizedError {
    case invalidLink, noMetadata, libraryResponse, playlistChanged, activePlaylist, trackChanged, ambiguousSource, unverifiedImport
    case unknownPlaybackQueue, sourceChanged, durationMismatch
    case musicProblem(String), importedButNotAdded(String)

    var errorDescription: String? {
        switch self {
        case .invalidLink: "Paste a link to one YouTube video or Spotify track, not a playlist or album."
        case .noMetadata: "No track title came back from the link. Try a different link."
        case .libraryResponse: "Music returned an unexpected response. Refresh Music and try again."
        case .playlistChanged: "That playlist has changed or is no longer editable. Refresh Music and choose a playlist again."
        case .activePlaylist: "Music has this playlist queued. In Music, choose Controls → Stop (pausing isn’t enough), or choose another playlist."
        case .unknownPlaybackQueue: "Sjel couldn’t tell which playlist Music has queued. In Music, choose Controls → Stop, then try again."
        case .sourceChanged: "The audio file changed after review. Choose it again before adding it."
        case .durationMismatch: "This source is a different length from the Spotify track. Choose the matching edition."
        case .trackChanged: "That local track is no longer available. Refresh Music and review the link again."
        case .ambiguousSource: "More than one library entry has this source. Review the existing copies before adding anything."
        case .unverifiedImport: "Music may have imported the audio, but Sjel couldn’t verify it. Check Recently Added before retrying."
        case .importedButNotAdded(let reason): "The track is in your Music library, but the playlist addition couldn’t be verified. \(reason)"
        case .musicProblem(let message): message
        }
    }
}
