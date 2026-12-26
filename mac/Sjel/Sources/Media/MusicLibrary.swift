import CryptoKit
import Foundation

struct MusicPlaylist: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

struct LocalMusicTrack: Identifiable, Equatable, Sendable {
    let id: String
    let details: MusicDetails
    let path: String
    let comment: String

    var available: Bool { path.hasPrefix("/") && FileManager.default.isReadableFile(atPath: path) }
}

struct MusicLibrarySnapshot: Sendable {
    let playlists: [MusicPlaylist]
    let tracks: [LocalMusicTrack]

    func matches(link: MusicLink, details: MusicDetails, imports: URL = MusicLibrary.importsRoot)
        -> (verified: LocalMusicTrack?, possible: [LocalMusicTrack]) {
        let keys = MusicLibrary.verifiedReferences(for: link, under: imports)
        let verified = tracks.filter { track in
            if let video = link.video, track.comment == MusicLink.marker(video) { return track.available }
            return (keys.contains(track.id.uppercased()) || keys.contains(track.path)) && track.available
                && details.agreesInLength(with: track.details) && (link.video == nil || details.duration > 0)
        }
        if verified.count == 1 { return (verified[0], []) }
        let name = Self.key(details.title)
        guard !name.isEmpty else { return (nil, Array(verified.prefix(6))) }
        let artists = Self.artists(details.artist)
        let similar = tracks.filter {
            Self.key($0.details.title) == name && $0.available
                && (artists.isEmpty || !Self.artists($0.details.artist).isDisjoint(with: artists))
        }
        var seen = Set<String>()
        return (nil, Array((verified + similar).filter { seen.insert($0.id).inserted }.prefix(6)))
    }

    private static func key(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    private static func artists(_ value: String) -> Set<String> {
        Set(value.components(separatedBy: CharacterSet(charactersIn: ",&;"))
            .map(key).filter { !$0.isEmpty })
    }
}

struct MusicLibrary: Sendable {
    static let importsRoot = URL.homeDirectory.appending(path: "Music/Smiverk Imports", directoryHint: .isDirectory)
    private static let bundle = "com.apple.Music"
    private let send: @Sendable (String, MediaOperation) throws -> Data

    init(send: @escaping @Sendable (String, MediaOperation) throws -> Data = Self.dispatch) {
        self.send = send
    }

    private static func dispatch(_ script: String, operation: MediaOperation) throws -> Data {
        let interceptor = try MediaWorker.tool("interceptor")
        do {
            return try MediaWorker.capture(interceptor, ["macos", "intent", "dispatch", "--bundle", bundle,
                                                         "--script", script], operation: operation, usingUserHome: true)
        } catch MediaError.failed(let output) {
            let message = output.components(separatedBy: "--- script ---").first ?? ""
            if message.contains("SJEL_OPEN_MUSIC") {
                throw MusicInboxError.musicProblem("Open Music on this Mac, then click Refresh Music.")
            }
            if message.contains("-1743") || message.localizedCaseInsensitiveContains("not authorized") {
                throw MusicInboxError.musicProblem("Allow Interceptor to control Music in System Settings → Privacy & Security → Automation, then refresh.")
            }
            if message.contains("SJEL_PLAYLIST_CHANGED") { throw MusicInboxError.playlistChanged }
            if message.contains("SJEL_TRACK_CHANGED") { throw MusicInboxError.trackChanged }
            if message.contains("SJEL_ACTIVE_PLAYLIST") { throw MusicInboxError.activePlaylist }
            if message.contains("SJEL_UNKNOWN_QUEUE") { throw MusicInboxError.unknownPlaybackQueue }
            throw MusicInboxError.musicProblem("Music didn’t complete the request. \(String(message.prefix(350)).trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private func result(_ body: String, operation: MediaOperation) throws -> Any {
        let content = """
        if application id "com.apple.Music" is not running then error "SJEL_OPEN_MUSIC"
        with timeout of 20 seconds
        \(body)
        end timeout
        """
        let data = try send(content, operation)
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = envelope["result"] else { throw MusicInboxError.libraryResponse }
        return result
    }

    func snapshot(operation: MediaOperation = MediaOperation()) throws -> MusicLibrarySnapshot {
        let payload = try result("""
        tell application id "com.apple.Music"
         set lib to library playlist 1
         set availablePlaylists to {}
         repeat with p in (get every user playlist)
          if not smart of p and not shared of p and (special kind of p as text) is "none" and visible of p then
           set end of availablePlaylists to {persistent ID of p, name of p}
          end if
         end repeat
         set trackColumns to {persistent ID of every file track of lib, name of every file track of lib, artist of every file track of lib, album of every file track of lib, duration of every file track of lib, comment of every file track of lib}
         set fileLocations to location of every file track of lib
        end tell
        set paths to {}
        repeat with itemPath in fileLocations
         if contents of itemPath is missing value then
          set end of paths to ""
         else
          set end of paths to POSIX path of (contents of itemPath)
         end if
        end repeat
        return {availablePlaylists, trackColumns, paths}
        """, operation: operation)
        return try Self.decodeSnapshot(payload)
    }

    static func decodeSnapshot(_ payload: Any) throws -> MusicLibrarySnapshot {
        guard let response = payload as? [Any], response.count == 3,
              let playlists = response[0] as? [[String]], let columns = response[1] as? [[Any]],
              columns.count == 6, let paths = response[2] as? [String], columns.allSatisfy({ $0.count == paths.count }),
              playlists.allSatisfy({ $0.count == 2 && validID($0[0]) }) else { throw MusicInboxError.libraryResponse }
        let tracks = try paths.indices.map { i in
            guard let id = columns[0][i] as? String, validID(id), let title = columns[1][i] as? String,
                  let duration = columns[4][i] as? Double, duration.isFinite else { throw MusicInboxError.libraryResponse }
            return LocalMusicTrack(id: id, details: MusicDetails(title: title, artist: columns[2][i] as? String ?? "",
                                                                 album: columns[3][i] as? String ?? "", duration: duration),
                                   path: paths[i], comment: columns[5][i] as? String ?? "")
        }
        let choices = playlists.map { MusicPlaylist(id: $0[0], name: $0[1]) }
        guard Set(choices.map(\.id)).count == choices.count, Set(tracks.map(\.id)).count == tracks.count else {
            throw MusicInboxError.libraryResponse
        }
        return MusicLibrarySnapshot(playlists: choices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                                    tracks: tracks)
    }

    /// Returns false for an existing playlist membership. No playlist is reordered or removed.
    func append(_ track: LocalMusicTrack, to playlist: MusicPlaylist) throws -> Bool {
        guard track.available, Self.validID(track.id) else { throw MusicInboxError.trackChanged }
        let selection = try Self.select(playlist)
        let answer = try result("""
        tell application id "com.apple.Music"
         \(selection)
         set lib to library playlist 1
         set hits to (get every file track of lib whose persistent ID is \(Self.quote(track.id)))
         if (count hits) is not 1 then error "SJEL_TRACK_CHANGED"
         set t to item 1 of hits
         set liveLocation to location of t
         if liveLocation is missing value then error "SJEL_TRACK_CHANGED"
         if (POSIX path of liveLocation) is not \(Self.quote(track.path)) then error "SJEL_TRACK_CHANGED"
         set beforeIDs to persistent ID of every track of p
         if \(Self.quote(track.id)) is in beforeIDs then return "already"
         set fileRef to id of t
         duplicate (file track id fileRef of lib) to p
         if (persistent ID of every track of p) is not (beforeIDs & {\(Self.quote(track.id))}) then error "SJEL_PLAYLIST_CHANGED"
         return "added"
        end tell
        """, operation: MediaOperation())
        guard let status = answer as? String, ["already", "added"].contains(status) else { throw MusicInboxError.libraryResponse }
        return status == "added"
    }

    func checkDestination(_ playlist: MusicPlaylist, operation: MediaOperation) throws {
        let selection = try Self.select(playlist)
        _ = try result("""
        tell application id "com.apple.Music"
         \(selection)
         return "ready"
        end tell
        """, operation: operation)
    }

    enum Outcome: Sendable {
        case imported, reused, alreadyPresent
    }

    struct ImportResult: Sendable {
        let outcome: Outcome
        let track: LocalMusicTrack
    }

    func importAudio(_ file: URL, source: URL?, to playlist: MusicPlaylist) throws -> ImportResult {
        let selection = try Self.select(playlist)
        let current = try snapshot()
        guard current.playlists.contains(playlist) else { throw MusicInboxError.playlistChanged }
        let marker = source.map(MusicLink.marker)
        let digest = try Self.hash(file)
        let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        func sameAudio(_ track: LocalMusicTrack) -> Bool {
            let location = URL(filePath: track.path)
            return track.available && (try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize) == bytes
                && (try? Self.hash(location)) == digest
        }
        let matches = current.tracks.filter { (marker != nil && $0.comment == marker) || sameAudio($0) }
        if matches.count > 1 { throw MusicInboxError.ambiguousSource }
        if let existing = matches.first {
            return ImportResult(outcome: try append(existing, to: playlist) ? .reused : .alreadyPresent, track: existing)
        }
        let markerCheck = marker.map { "if (count (every file track of lib whose comment is \(Self.quote($0)))) > 0 then return \"existing\"" } ?? ""
        let submitted: Any
        do {
            submitted = try result("""
            set audioFile to (POSIX file \(Self.quote(file.path))) as alias
            tell application id "com.apple.Music"
             \(selection)
             set lib to library playlist 1
             \(markerCheck)
             add {audioFile} to lib
             return "submitted"
            end tell
            """, operation: MediaOperation())
        } catch MusicInboxError.playlistChanged { throw MusicInboxError.playlistChanged }
          catch MusicInboxError.activePlaylist { throw MusicInboxError.activePlaylist }
          catch MusicInboxError.unknownPlaybackQueue { throw MusicInboxError.unknownPlaybackQueue }
          catch { throw MusicInboxError.unverifiedImport }
        let found: [LocalMusicTrack]
        do { found = try snapshot().tracks.filter(sameAudio) }
        catch { throw MusicInboxError.unverifiedImport }
        guard let track = found.first, found.count == 1,
              marker == nil || track.comment == marker else { throw MusicInboxError.unverifiedImport }
        let appended: Bool
        do { appended = try append(track, to: playlist) }
        catch { throw MusicInboxError.importedButNotAdded(error.localizedDescription) }
        let outcome: Outcome = appended ? (submitted as? String == "submitted" ? .imported : .reused) : .alreadyPresent
        return ImportResult(outcome: outcome, track: track)
    }

    private static func select(_ playlist: MusicPlaylist) throws -> String {
        guard validID(playlist.id) else { throw MusicInboxError.playlistChanged }
        return """
        set playlistMatches to (get every user playlist whose persistent ID is \(quote(playlist.id)))
        if (count playlistMatches) is not 1 then error "SJEL_PLAYLIST_CHANGED"
        set p to item 1 of playlistMatches
        considering case
         if name of p is not \(quote(playlist.name)) then error "SJEL_PLAYLIST_CHANGED"
        end considering
        if smart of p or shared of p or (special kind of p as text) is not "none" or not visible of p then error "SJEL_PLAYLIST_CHANGED"
        if player state is not stopped then
         set queueID to ""
         try
          set queueID to persistent ID of current playlist
         end try
         if queueID is "" then error "SJEL_UNKNOWN_QUEUE"
         if queueID is \(quote(playlist.id)) then error "SJEL_ACTIVE_PLAYLIST"
        end if
        """
    }

    private static func validID(_ value: String) -> Bool { value.wholeMatch(of: /[0-9A-Fa-f]{16}/) != nil }

    static func quote(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r").replacingOccurrences(of: "\n", with: "\\n") + "\""
    }

    private static func hash(_ url: URL) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var digest = SHA256()
        while let bytes = try file.read(upToCount: 1024 * 1024), !bytes.isEmpty { digest.update(data: bytes) }
        return digest.finalize()
    }

    // The batch importer already records verified releases and the source used to recover them.
    private static func rowMatches(_ row: [String: Any], link: MusicLink) -> Bool {
        switch link {
        case .spotify(let url, let id):
            return (row["spotify_uri"] as? String) == "spotify:track:\(id)" || (row["spotify"] as? String) == url.absoluteString
        case .youtube(let video):
            guard let source = (row["audio_source"] ?? row["source"]) as? String else { return false }
            return (try? MediaPlan.singleVideoURL(source)) == video
        }
    }

    static func verifiedReferences(for link: MusicLink, under root: URL) -> Set<String> {
        let files = FileManager.default
        let batches = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                      options: [.skipsHiddenFiles])) ?? []
        var keys = Set<String>()
        for batch in batches {
            guard let facts = try? batch.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  facts.isDirectory == true, facts.isSymbolicLink == false else { continue }
            let ledger = batch.appending(path: "Verified in Music.json")
            guard let info = try? ledger.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize, size < 4 * 1024 * 1024,
                  let data = try? Data(contentsOf: ledger), let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            if case .spotify(let url, let id) = link, let map = json as? [String: String],
               let path = map["spotify:track:\(id)"] ?? map[url.absoluteString], path.hasPrefix("/") {
                keys.insert(path)
            } else if let rows = json as? [[String: Any]] {
                for row in rows where rowMatches(row, link: link) {
                    let live = row["live"] as? [String: Any] ?? [:]
                    if let pid = (row["persistent_id"] ?? live["pid"]) as? String, validID(pid) {
                        keys.insert(pid.uppercased())
                    } else if let path = (row["media_path"] ?? live["path"]) as? String, path.hasPrefix("/") {
                        keys.insert(path)
                    }
                }
            }
        }
        return keys
    }
}
