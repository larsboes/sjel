import SjelKit
import Foundation
import Observation
import SwiftUI

/// Imports a DJ set as cuts into its own playlist inside the Music folder DJ Sets. The `music set`
/// CLI owns the import. This view finds or identifies the tracklist and lets you check it first.
@MainActor @Observable final class DJSetJob {
    struct Probe: Decodable, Sendable {
        let title: String
        let artist: String
        let durationHms: String
        let tracklistSource: String
        let tracklistText: String
    }

    struct Placed: Decodable, Sendable {
        let playlist: String
        let folder: String
        let tracks: Int
    }

    private struct Source: Decodable { let path: String }

    var link = ""
    var artist = ""
    var album = ""
    var style = ""
    var tracklist = ""
    private(set) var tracklistSource = ""
    private(set) var duration = ""
    private(set) var styles: [String] = []
    private(set) var progress: String?
    private(set) var fraction: Double?
    private(set) var error: String?
    private(set) var receipt: String?
    private var task: Task<Void, Never>?

    var busy: Bool { task != nil }
    var trackCount: Int { tracklist.split(separator: "\n").filter { $0.contains(":") }.count }
    var readyToImport: Bool {
        !busy && trackCount > 0 && !trim(artist).isEmpty && !trim(album).isEmpty && (try? video()) != nil
    }

    func loadStyles() async {
        guard styles.isEmpty, let data = try? await MusicTool.run(["set-styles"]),
              let found = try? MusicTool.decodeLast([String].self, from: data) else { return }
        styles = found
    }

    func findTracklist() {
        run("Reading the video and looking for a tracklist…") { job in
            let url = try job.video()
            let data = try await MusicTool.run(["probe", "--comments", url.absoluteString])
            let found = try MusicTool.decodeLast(Probe.self, from: data)
            job.duration = found.durationHms
            if job.trim(job.album).isEmpty { job.album = found.title }
            if job.trim(job.artist).isEmpty { job.artist = found.artist }
            job.tracklist = found.tracklistText
            job.tracklistSource = found.tracklistSource
            if found.tracklistText.isEmpty {
                job.receipt = "No tracklist in the chapters, description or top comments. Identify the tracks with Shazam or type them in."
            }
        }
    }

    func identify() {
        run("Downloading the set audio…") { job in
            let url = try job.video()
            let data = try await MusicTool.run(["source", url.absoluteString])
            let file = URL(filePath: try MusicTool.decodeLast(Source.self, from: data).path)
            job.progress = "Identifying tracks with Shazam…"
            let tracks = try await ShazamTracklist.identify(file) { value in
                Task { @MainActor in job.fraction = value }
            }
            job.tracklist = ShazamTracklist.text(tracks)
            job.tracklistSource = "Shazam"
            job.receipt = tracks.isEmpty
                ? "Shazam identified no tracks. Type the tracklist in, or import the set as one track in Music Playlist."
                : "Shazam identified \(tracks.count) tracks. Start times are estimates: check them before you import."
        }
    }

    func importSet() {
        guard readyToImport else { return }
        run("Downloading and cutting the set…") { job in
            let url = try job.video()
            let file = FileManager.default.temporaryDirectory.appending(path: "sjel-set-\(UUID().uuidString).txt")
            try job.tracklist.write(to: file, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: file) }
            var arguments = ["set", url.absoluteString, "--tracklist", file.path,
                             "--artist", job.trim(job.artist), "--album", job.trim(job.album)]
            if !job.style.isEmpty { arguments += ["--folder", job.style] }
            let data = try await MusicTool.run(arguments) { line in
                let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, !text.hasPrefix("{") else { return }
                Task { @MainActor in job.progress = text }
            }
            let placed = try MusicTool.decodeLast(Placed.self, from: data)
            job.receipt = "Added \(placed.tracks) cuts to \(placed.folder) → \(placed.playlist)."
        }
    }

    func cancel() {
        task?.cancel()
        progress = "Stopping…"
    }

    private func video() throws -> URL { try MediaPlan.singleVideoURL(link) }

    private func trim(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func run(_ message: String, _ body: @escaping @MainActor (DJSetJob) async throws -> Void) {
        guard !busy else { return }
        error = nil
        receipt = nil
        progress = message
        fraction = nil
        task = Task {
            do { try await body(self) }
            catch is CancellationError { receipt = "Stopped. Check Music's Recently Added before you try again." }
            catch { self.error = error.localizedDescription }
            progress = nil
            fraction = nil
            task = nil
        }
    }
}

struct DJSetSections: View {
    @Bindable var job: DJSetJob

    var body: some View {
        Section {
            TextField("YouTube link", text: $job.link, prompt: Text("https://www.youtube.com/watch?v=…"))
            Button("Find Tracklist", systemImage: "list.bullet.rectangle") { job.findTracklist() }
                .disabled(job.busy || job.link.isEmpty)
        } header: { Text("DJ set") }

        Section {
            TextField("DJ or act", text: $job.artist)
            TextField("Set name", text: $job.album)
            Picker("Folder", selection: $job.style) {
                Text("DJ Sets").tag("")
                ForEach(job.styles, id: \.self) { Text("DJ Sets → \($0)").tag($0) }
            }
        } header: { Text("Music") }

        Section {
            TextEditor(text: $job.tracklist)
                .font(.body.monospaced())
                .frame(minHeight: 160)
            HStack {
                Text(summary).foregroundStyle(SjelText.secondary)
                Spacer()
                Button("Identify with Shazam", systemImage: "shazam.logo") { job.identify() }
                    .disabled(job.busy || job.link.isEmpty)
            }
        } header: {
            Text("Tracklist")
        } footer: {
            Text("One line per track: start time, then Artist - Title. Check a tracklist from a comment or "
                 + "from Shazam against the recording before you import.")
        }

        Section {
            if let progress = job.progress {
                HStack {
                    if let fraction = job.fraction { ProgressView(value: fraction).frame(width: 120) }
                    else { ProgressView().controlSize(.small) }
                    Text(progress).lineLimit(2).foregroundStyle(SjelText.secondary)
                    Spacer()
                    Button("Stop", systemImage: "stop.circle") { job.cancel() }
                }
            }
            if let error = job.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
            }
            if let receipt = job.receipt {
                Label(receipt, systemImage: "checkmark.circle").foregroundStyle(SjelText.secondary).textSelection(.enabled)
            }
            Button("Import Set", systemImage: "square.and.arrow.down") { job.importSet() }
                .buttonStyle(.glassProminent)
                .disabled(!job.readyToImport)
        } footer: {
            Text("Sjel cuts the set at each start time and adds the cuts in order to a new playlist "
                 + "“DJ — Set name” in the chosen folder. The cuts are tagged for gapless playback.")
        }
        .task { await job.loadStyles() }
    }

    private var summary: String {
        let count = "\(job.trackCount) tracks"
        let source = job.tracklistSource.isEmpty ? "" : " from the \(job.tracklistSource)"
        let length = job.duration.isEmpty ? "" : " · set length \(job.duration)"
        return count + source + length
    }
}
