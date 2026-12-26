import SjelKit
import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable final class MusicInboxJob {
    struct Review: Sendable {
        let link: MusicLink
        let details: MusicDetails
    }

    var linkText = ""
    var alternativeLink = ""
    var playlistID: String?
    var chosenTrackID: String?
    var confirmedEdition = false
    var videoTitle = ""
    var videoArtist = ""
    var videoAlbum = ""
    private(set) var review: Review?
    private(set) var alternative: MusicIntakeSource?
    private(set) var snapshot: MusicLibrarySnapshot?
    private(set) var verified: LocalMusicTrack?
    private(set) var candidates: [LocalMusicTrack] = []
    private(set) var progress: String?
    private(set) var error: String?
    private(set) var receipt: String?
    private(set) var canCancel = false
    private var operation: MediaOperation?
    private let library = MusicLibrary()
    private let helper = Bundle.main.url(forResource: "music", withExtension: nil)

    var busy: Bool { operation != nil }
    var playlist: MusicPlaylist? { snapshot?.playlists.first { $0.id == playlistID } }
    var isSpotify: Bool { if case .spotify = review?.link { true } else { false } }
    var currentSource: MusicIntakeSource? {
        if let verified { return .library(verified) }
        if let selected = candidates.first(where: { $0.id == chosenTrackID }) { return .library(selected) }
        if let url = review?.link.video, let details = review?.details {
            return .video(url, MusicDetails(title: videoTitle, artist: videoArtist, album: videoAlbum, duration: details.duration))
        }
        return alternative
    }

    var readyToAdd: Bool {
        guard !busy, let currentSource, playlist != nil,
              !currentSource.details.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if verified != nil { return true }
        if isSpotify, let reference = review?.details, !reference.agreesInLength(with: currentSource.details) { return false }
        return (!isSpotify && chosenTrackID == nil) || confirmedEdition
    }

    var hasDifferentDuration: Bool {
        guard isSpotify, verified == nil, let reference = review?.details, let source = currentSource else { return false }
        return !reference.agreesInLength(with: source.details)
    }

    func changeLink(_ value: String) {
        guard value != linkText else { return }
        linkText = value
        resetReview()
    }

    func changeAlternativeLink(_ value: String) {
        guard value != alternativeLink else { return }
        alternativeLink = value
        if case .video = alternative {
            alternative = nil
            confirmedEdition = false
        }
    }

    func resetReview() {
        review = nil
        alternative = nil
        alternativeLink = ""
        chosenTrackID = nil
        confirmedEdition = false
        verified = nil
        candidates = []
        receipt = nil
        error = nil
    }

    func reviewLink() {
        guard !busy else { return }
        resetReview()
        let link: MusicLink
        do { link = try MusicLink(linkText) }
        catch { show(error); return }
        let library = self.library
        let helper = self.helper
        work("Reviewing track and Music library…", run: { operation in
            let snapshot = try library.snapshot(operation: operation)
            let details: MusicDetails
            do { details = try link.inspect(helper: helper, operation: operation) }
            catch {
                // A previously verified Spotify import can still be reviewed offline.
                try operation.check()
                let empty = MusicDetails(title: "", artist: "", album: "", duration: 0)
                guard case .spotify = link, let track = snapshot.matches(link: link, details: empty).verified else { throw error }
                details = track.details
            }
            return (Review(link: link, details: details), snapshot, snapshot.matches(link: link, details: details))
        }, complete: { value in
            self.review = value.0
            self.videoTitle = value.0.details.title
            self.videoArtist = value.0.details.artist
            self.videoAlbum = value.0.details.album
            self.update(value.1, verified: value.2.verified, possible: value.2.possible)
        })
    }

    func refresh() {
        let library = self.library
        let review = self.review
        work("Reading Music playlists…", run: { operation in
            let snapshot = try library.snapshot(operation: operation)
            let matches = review.map { snapshot.matches(link: $0.link, details: $0.details) }
            return (snapshot, matches?.verified, matches?.possible ?? [])
        }, complete: { self.update($0.0, verified: $0.1, possible: $0.2) })
    }

    private func update(_ snapshot: MusicLibrarySnapshot, verified: LocalMusicTrack?, possible: [LocalMusicTrack]) {
        self.snapshot = snapshot
        self.verified = verified
        candidates = possible
        if !snapshot.playlists.contains(where: { $0.id == playlistID }) { playlistID = nil }
        if !possible.contains(where: { $0.id == chosenTrackID }) { chosenTrackID = nil }
        confirmedEdition = false
    }

    func chooseFile(_ result: Result<URL, any Error>) {
        guard !busy else { return }
        switch result {
        case .success(let url):
            if !isSpotify { resetReview(); linkText = "" }
            chooseAlternative("Checking audio file…") { .file(try MusicFile(url: url, operation: $0)) }
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError { show(error) }
        }
    }

    func reviewAlternative() {
        guard !busy else { return }
        guard let url = (try? MusicLink(alternativeLink))?.video else {
            show(MusicInboxError.musicProblem("Enter a single YouTube video link for the audio source."))
            return
        }
        let helper = self.helper
        chooseAlternative("Checking YouTube source…") { operation in
            .video(url, try MusicLink.youtube(url).inspect(helper: helper, operation: operation))
        }
    }

    private func chooseAlternative(_ label: String, read: @escaping @Sendable (MediaOperation) throws -> MusicIntakeSource) {
        alternative = nil
        chosenTrackID = nil
        confirmedEdition = false
        let reference = review?.details
        let existingSnapshot = snapshot
        let library = self.library
        work(label, run: { operation in
            let source = try read(operation)
            if let reference, !reference.agreesInLength(with: source.details) { throw MusicInboxError.durationMismatch }
            let snapshot = try existingSnapshot ?? library.snapshot(operation: operation)
            return (source, snapshot)
        }, complete: { value in
            self.alternative = value.0
            self.snapshot = value.1
        })
    }

    func add() {
        guard readyToAdd, var source = currentSource, let playlist else { return }
        if isSpotify, let details = review?.details, case .video(let url, _) = source {
            // The reviewed Spotify edition supplies tags, not audio.
            source = .video(url, details)
        }
        let selection = source
        let intake = MusicIntake(library: library, helper: helper)
        work("Preparing to add to \(playlist.name)…", asyncRun: { [weak self] operation in
            try await intake.add(selection, to: playlist, operation: operation) { [weak self] in
                await self?.writing(to: playlist)
            }
        }, complete: { result in
            let title = result.track.details.title
            self.receipt = switch result.outcome {
            case .imported: "Imported “\(title)” and added it to \(playlist.name)."
            case .reused: "Added “\(title)” from your library to \(playlist.name). No new file imported."
            case .alreadyPresent: "“\(title)” is already in \(playlist.name). Nothing changed."
            }
            self.verified = result.track
            self.confirmedEdition = false
        })
    }

    private func writing(to playlist: MusicPlaylist) {
        canCancel = false
        progress = "Adding to \(playlist.name) and checking Music…"
    }

    private func show(_ error: any Error) { self.error = error.localizedDescription; receipt = nil }

    func cancel() {
        guard canCancel else { return }
        operation?.cancel()
        canCancel = false
        progress = "Cancelling…"
    }

    private func work<T: Sendable>(_ label: String, run: @escaping @Sendable (MediaOperation) throws -> T,
                                   complete: @escaping (T) -> Void) {
        work(label, asyncRun: { try run($0) }, complete: complete)
    }

    private func work<T: Sendable>(_ label: String, asyncRun: @escaping @Sendable (MediaOperation) async throws -> T,
                                   complete: @escaping (T) -> Void) {
        guard !busy else { return }
        let operation = MediaOperation()
        self.operation = operation
        canCancel = true
        progress = label
        error = nil
        receipt = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                do { return Result<T, any Error>.success(try await asyncRun(operation)) }
                catch { return .failure(error) }
            }.value
            self.operation = nil
            canCancel = false
            progress = nil
            switch result {
            case .success(let value): complete(value)
            case .failure(let error) where error is CancellationError: receipt = "Cancelled. Music was not changed."
            case .failure(let error): show(error)
            }
        }
    }
}

struct MusicInboxSections: View {
    @Bindable var job: MusicInboxJob
    @State private var choosingFile = false

    var body: some View {
        Section("1. Source") {
            TextField("Track link", text: Binding(get: { job.linkText }, set: job.changeLink),
                      prompt: Text("YouTube video or Spotify track"))
                .onSubmit { if !job.linkText.isEmpty { job.reviewLink() } }
            HStack {
                Button("Paste Link", systemImage: "clipboard") {
                    if let text = NSPasteboard.general.string(forType: .string) { job.changeLink(text); job.reviewLink() }
                }
                Button("Review Link") { job.reviewLink() }.disabled(job.linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                if !job.isSpotify { chooseFileButton }
            }
            Text("If you paste into the field, press Return or click Review Link. Only import media you’re allowed to save.")
                .font(.callout).foregroundStyle(SjelText.secondary)
        }
        .disabled(job.busy)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.audio]) { job.chooseFile($0) }

        if let review = job.review {
            Section("2. Review track") {
                if job.isSpotify {
                    trackSummary(review.details, icon: "link", note: "Spotify reference · metadata only")
                } else if job.verified == nil, job.chosenTrackID == nil {
                    TextField("Title", text: $job.videoTitle)
                    TextField("Artist", text: $job.videoArtist)
                    TextField("Album", text: $job.videoAlbum)
                    if let duration = review.details.durationLabel { LabeledContent("Duration", value: duration) }
                }
                if let verified = job.verified {
                    trackSummary(verified.details, icon: "checkmark.seal", note: "Verified local track · no download needed")
                } else {
                    if !job.candidates.isEmpty {
                        Picker("Possible match in Music", selection: $job.chosenTrackID) {
                            Text("Don’t use a library match").tag(nil as String?)
                            ForEach(job.candidates) { track in Text(description(track.details)).tag(Optional(track.id)) }
                        }
                        .onChange(of: job.chosenTrackID) { job.confirmedEdition = false }
                    }
                    if job.isSpotify, job.chosenTrackID == nil {
                        Text("Spotify doesn’t supply importable audio. Choose your own copy of this edition or give a YouTube link you can save.")
                            .font(.callout).foregroundStyle(SjelText.secondary)
                        HStack {
                            TextField("Audio source", text: Binding(get: { job.alternativeLink }, set: job.changeAlternativeLink),
                                      prompt: Text("Matching YouTube link"))
                                .onSubmit { if !job.alternativeLink.isEmpty { job.reviewAlternative() } }
                            Button("Check Source") { job.reviewAlternative() }.disabled(job.alternativeLink.isEmpty)
                            chooseFileButton
                        }
                        if let source = job.alternative {
                            trackSummary(source.details, icon: "waveform", note: "Selected audio source")
                        }
                    }
                    if job.hasDifferentDuration {
                        Text("This copy is a different length. Choose the matching edition.").foregroundStyle(.orange)
                    } else if job.chosenTrackID != nil || (job.isSpotify && job.alternative != nil) {
                        Toggle("I checked that this is the same recording and edition", isOn: $job.confirmedEdition)
                    }
                }
            }.disabled(job.busy)
        } else if let source = job.currentSource {
            Section("2. Review track") {
                trackSummary(source.details, icon: "waveform", note: "Local audio · original tags and artwork are kept")
            }.disabled(job.busy)
        }

        Section("3. Destination") {
            HStack {
                if let snapshot = job.snapshot, !snapshot.playlists.isEmpty {
                    Picker("Playlist", selection: $job.playlistID) {
                        Text("Choose a playlist…").tag(nil as String?)
                        ForEach(snapshot.playlists) { playlist in
                            let duplicateName = snapshot.playlists.filter { $0.name == playlist.name }.count > 1
                            Text(duplicateName ? "\(playlist.name) (\(playlist.id.suffix(6)))" : playlist.name).tag(Optional(playlist.id))
                        }
                    }
                    .accessibilityIdentifier("music-playlist")
                } else {
                    Text(job.snapshot == nil ? "Open Music to load your playlists." : "No editable playlists found. Create one in Music, then refresh.")
                        .foregroundStyle(SjelText.secondary)
                }
                Spacer()
                Button("Refresh Music", systemImage: "arrow.clockwise") { job.refresh() }
            }.disabled(job.busy)
            HStack {
                Button("Add to Music", systemImage: "music.note") { job.add() }
                    .buttonStyle(.glassProminent).disabled(!job.readyToAdd)
                if let progress = job.progress {
                    ProgressView().controlSize(.small)
                    Text(progress).foregroundStyle(SjelText.secondary)
                    if job.canCancel { Button("Cancel") { job.cancel() } }
                }
            }
            if let receipt = job.receipt { Label(receipt, systemImage: "checkmark.circle").foregroundStyle(SjelText.secondary) }
            if let error = job.error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).textSelection(.enabled)
            }
            Text("Tracks are appended without starting playback, changing artwork, or creating a playlist. No Apple Music subscription needed.")
                .font(.callout).foregroundStyle(SjelText.secondary)
        }
    }

    private var chooseFileButton: some View {
        Button("Choose Audio File…", systemImage: "doc") { choosingFile = true }
    }

    private func trackSummary(_ details: MusicDetails, icon: String, note: String) -> some View {
        LabeledContent {
            if let duration = details.durationLabel { Text(duration).monospacedDigit() }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Label(details.title, systemImage: icon).font(.headline)
                let subtitle = [details.artist, details.album].filter { !$0.isEmpty }.joined(separator: " · ")
                if !subtitle.isEmpty { Text(subtitle).foregroundStyle(SjelText.secondary) }
                Text(note).font(.callout).foregroundStyle(SjelText.secondary)
            }
        }
    }

    private func description(_ details: MusicDetails) -> String {
        [details.title, details.artist, details.album, details.durationLabel ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
