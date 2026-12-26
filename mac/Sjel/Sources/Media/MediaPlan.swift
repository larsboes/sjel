import Foundation
import UniformTypeIdentifiers

enum MediaKind: String, CaseIterable, Identifiable, Sendable {
    case video = "Video", audio = "Audio"
    var id: Self { self }
}

enum MediaInput: Sendable {
    case link(String), file(URL)
}

struct MediaPlan: Sendable {
    let kind: MediaKind
    let source: URL
    let destination: URL
    let output: URL
    let title: String
    let artist: String
    let album: String

    init(kind: MediaKind, input: MediaInput, destination: URL, name: String, title: String = "",
         artist: String = "", album: String = "") throws {
        self.kind = kind
        let ext: String
        switch input {
        case .link(let raw):
            source = kind == .video ? try VideoLink(raw).url : try Self.singleVideoURL(raw)
            ext = kind == .video ? "mp4" : "m4a"
        case .file(let file):
            try Self.checkFileArea(file)
            let suffix = file.pathExtension.lowercased()
            let type = UTType(filenameExtension: suffix)
            guard type?.conforms(to: .movie) == true || (kind == .audio && type?.conforms(to: .audio) == true),
                  suffix.range(of: #"^[a-z0-9]{1,10}$"#, options: .regularExpression) != nil else {
                throw MediaError.unsupportedFile
            }
            source = file
            ext = kind == .video ? suffix : "m4a"
        }
        try Self.checkFileArea(destination)
        let fields = [title, artist, album].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard fields.allSatisfy({ $0.utf8.count <= 400 && $0.rangeOfCharacter(from: .controlCharacters) == nil }),
              kind == .video || !fields[0].isEmpty else { throw MediaError.invalidTags }
        let stem = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stem.isEmpty, !stem.hasPrefix("."), !stem.hasSuffix("."), stem.utf8.count <= 200,
              stem.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil else {
            throw MediaError.invalidName
        }
        self.title = fields[0]
        self.artist = fields[1]
        self.album = fields[2]
        self.destination = destination
        output = destination.appending(path: "\(stem).\(ext)")
    }

    static func singleVideoURL(_ raw: String) throws -> URL {
        guard let url = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { throw MediaError.invalidLink }
        let path = url.path.split(separator: "/")
        let id: String?
        if host == "youtu.be", path.count == 1 { id = String(path[0]) }
        else if ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"].contains(host) {
            if path == ["watch"] {
                let values = url.queryItems?.filter { $0.name == "v" } ?? []
                id = values.count == 1 ? values[0].value : nil
            } else if path.count == 2, ["shorts", "live"].contains(path[0]) { id = String(path[1]) }
            else { id = nil }
        } else { id = nil }
        guard let id, id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil,
              let canonical = URL(string: "https://www.youtube.com/watch?v=\(id)") else { throw MediaError.invalidLink }
        return canonical
    }

    static func youtubeID(_ url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
    }

    static func checkFileArea(_ file: URL) throws {
        guard file.isFileURL, !SjelPaths.isUnder(file, in: SjelPaths.vault),
              !file.resolvingSymlinksInPath().pathComponents.contains(where: { $0.lowercased().hasSuffix(".photoslibrary") }) else {
            throw MediaError.protectedArea
        }
    }
}

/// A link the Video tab can save: one YouTube video or one Instagram reel or post.
struct VideoLink: Equatable, Sendable {
    let url: URL
    /// File name without extension. The same link always gets the same name, so a second save
    /// of one reel stops at the existing file.
    let name: String
    let site: Site

    enum Site: Sendable {
        case youtube, instagram

        var defaultFolder: URL {
            switch self {
            case .youtube: URL.downloadsDirectory
            case .instagram: URL.moviesDirectory.appending(path: "Reels", directoryHint: .isDirectory)
            }
        }
    }

    private static let instagramHosts: Set = ["instagram.com", "www.instagram.com", "m.instagram.com"]
    private static let instagramKinds: [Substring: String] = ["reel": "reel", "reels": "reel", "p": "p", "tv": "p"]

    init(_ raw: String) throws {
        if let video = try? MediaPlan.singleVideoURL(raw), let id = MediaPlan.youtubeID(video) {
            (url, name, site) = (video, "youtube-\(id)", .youtube)
            return
        }
        guard let parts = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443, let host = parts.host?.lowercased(),
              Self.instagramHosts.contains(host) else { throw MediaError.invalidVideoLink }
        var path = parts.path.split(separator: "/")
        // Shared links sometimes carry the account first: /<account>/reel/<code>/.
        if path.count == 3 { path.removeFirst() }
        guard path.count == 2, let kind = Self.instagramKinds[path[0]],
              path[1].wholeMatch(of: /[A-Za-z0-9_-]{5,64}/) != nil,
              let canonical = URL(string: "https://www.instagram.com/\(kind)/\(path[1])/") else {
            throw MediaError.invalidVideoLink
        }
        (url, name, site) = (canonical, "instagram-\(path[1])", .instagram)
    }
}

enum MediaError: LocalizedError {
    case invalidLink, invalidVideoLink, invalidName, invalidTags, unsupportedFile, protectedArea, missingFolder, alreadyExists, noOutput
    case missingTool(String), vpnDisconnected(String), failed(String)

    var errorDescription: String? {
        switch self {
        case .invalidLink: "Enter the HTTPS link of a single YouTube video, Short or livestream recording. Playlists aren’t supported."
        case .invalidVideoLink: "Enter the HTTPS link of one YouTube video or one Instagram reel or post. Playlists and profiles aren’t supported."
        case .invalidName: "Enter a file name without its extension, slashes or colons."
        case .invalidTags: "Enter a track title. Keep the title, artist and album on one line each."
        case .unsupportedFile: "Choose a supported local audio or video file."
        case .protectedArea: "Choose a location outside the Obsidian vault and Photos library."
        case .missingFolder: "Choose an existing destination folder."
        case .alreadyExists: "A file already exists at this destination. Choose a different name."
        case .noOutput: "No complete media file was produced."
        case .missingTool(let tool): "\(tool) isn’t available on this Mac. Sjel doesn’t install or update tools automatically."
        case .vpnDisconnected(let vpn): "\(vpn) isn’t connected. Connect it, then try again."
        case .failed(let output): output.isEmpty ? "The media command failed." : output
        }
    }
}
