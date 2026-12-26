import CryptoKit
import Foundation

struct MusicFile: Sendable {
    let url: URL
    let details: MusicDetails
    let comment: String
    private let changed: Date
    private let size: Int
    private static let extensions: Set<String> = ["m4a", "mp3", "wav", "aif", "aiff", "caf"]

    init(url: URL, operation: MediaOperation) throws {
        try MediaPlan.checkFileArea(url)
        guard Self.extensions.contains(url.pathExtension.lowercased()) else {
            throw MusicInboxError.musicProblem("Choose an M4A, MP3, WAV, AIFF or CAF file that Music can import.")
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        self.url = url.resolvingSymlinksInPath()
        let (changed, size) = try Self.revision(self.url)
        self.changed = changed
        self.size = size
        let probe = try MediaWorker.tool("ffprobe")
        let output = try MediaWorker.capture(probe, ["-v", "error", "-select_streams", "a:0", "-show_entries",
            "stream=codec_type:format=duration:format_tags=title,artist,album,comment", "-of", "json", self.url.path], operation: operation)
        let response = try JSONDecoder().decode(Probe.self, from: output)
        guard !response.streams.isEmpty, let duration = Double(response.format.duration ?? ""), duration.isFinite, duration > 0 else {
            throw MediaError.unsupportedFile
        }
        let tags = response.format.tags ?? [:]
        func tag(_ key: String) -> String { tags.first { $0.key.lowercased() == key }?.value ?? "" }
        let title = tag("title")
        comment = tag("comment")
        details = MusicDetails(title: title.isEmpty ? url.deletingPathExtension().lastPathComponent : title,
                               artist: tag("artist"), album: tag("album"), duration: duration)
    }

    func checkUnchanged() throws {
        guard let revision = try? Self.revision(url), revision == (changed, size) else { throw MusicInboxError.sourceChanged }
    }

    private static func revision(_ url: URL) throws -> (Date, Int) {
        let stats = try url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey])
        guard stats.isRegularFile == true, let modified = stats.contentModificationDate, let size = stats.fileSize, size > 0 else {
            throw MediaError.unsupportedFile
        }
        return (modified, size)
    }

    private struct Probe: Decodable {
        struct Stream: Decodable { let codec_type: String }
        struct Format: Decodable { let duration: String?; let tags: [String: String]? }
        let streams: [Stream]
        let format: Format
    }
}

enum MusicIntakeSource: Sendable {
    case file(MusicFile), video(URL, MusicDetails), library(LocalMusicTrack)

    var details: MusicDetails {
        switch self {
        case .file(let file): file.details
        case .video(_, let details): details
        case .library(let track): track.details
        }
    }
}

struct MusicIntake: Sendable {
    let library: MusicLibrary
    let helper: URL?
    var downloads = MusicLibrary.importsRoot.appending(path: "From Smiverk", directoryHint: .isDirectory)

    func add(_ source: MusicIntakeSource, to playlist: MusicPlaylist, operation: MediaOperation,
             onWrite: @Sendable () async -> Void) async throws -> MusicLibrary.ImportResult {
        try library.checkDestination(playlist, operation: operation)
        try operation.check()
        switch source {
        case .library(let track):
            await onWrite()
            try operation.check()
            return MusicLibrary.ImportResult(outcome: try library.append(track, to: playlist) ? .reused : .alreadyPresent, track: track)
        case .file(let file):
            try file.checkUnchanged()
            await onWrite()
            try operation.check()
            return try library.importAudio(file.url, source: nil, to: playlist)
        case .video(let url, let details):
            let previous = try library.snapshot(operation: operation).tracks.filter { $0.comment == MusicLink.marker(url) }
            if previous.count > 1 { throw MusicInboxError.ambiguousSource }
            if let track = previous.first {
                await onWrite()
                try operation.check()
                return MusicLibrary.ImportResult(outcome: try library.append(track, to: playlist) ? .reused : .alreadyPresent, track: track)
            }
            return try await prepareVideo(url, details: details, playlist: playlist, operation: operation, onWrite: onWrite)
        }
    }

    private func prepareVideo(_ url: URL, details: MusicDetails, playlist: MusicPlaylist, operation: MediaOperation,
                              onWrite: @Sendable () async -> Void) async throws -> MusicLibrary.ImportResult {
        let key = SHA256.hash(data: try JSONEncoder().encode([url.absoluteString, details.title, details.artist, details.album]))
            .map { String(format: "%02x", $0) }.joined()
        let folder = downloads.appending(path: key, directoryHint: .isDirectory)
        try MediaPlan.checkFileArea(folder)
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stem = details.title.split(whereSeparator: { "/\\:".contains($0) || $0.isNewline }).joined(separator: " - ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let name = String(String.UnicodeScalarView(stem.unicodeScalars.prefix(45)))
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let plan = try MediaPlan(kind: .audio, input: .link(url.absoluteString), destination: folder,
                                 name: name.isEmpty ? "Audio" : name, title: details.title, artist: details.artist, album: details.album)
        let output: URL
        let recovering = files.fileExists(atPath: plan.output.path)
        if recovering {
            let facts = try plan.output.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard facts.isSymbolicLink == false, facts.isRegularFile == true else { throw MediaError.alreadyExists }
            output = plan.output
        } else {
            output = try MediaWorker.save(plan, musicScript: helper, operation: operation, preparingForMusic: true)
        }
        do {
            let audio = try MusicFile(url: output, operation: operation)
            guard audio.comment == MusicLink.marker(url) else { throw MusicInboxError.sourceChanged }
            guard details.agreesInLength(with: audio.details) else { throw MusicInboxError.durationMismatch }
            await onWrite()
            try operation.check()
        } catch {
            if !recovering { try? files.removeItem(at: output) }
            throw error
        }
        let result = try library.importAudio(output, source: url, to: playlist)
        // Music can either copy the file or use it in place, depending on its settings.
        if URL(filePath: result.track.path).resolvingSymlinksInPath() != output.resolvingSymlinksInPath() {
            try? files.removeItem(at: output)
        }
        return result
    }
}
