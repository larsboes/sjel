import SjelKit
import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable final class MediaJob {
    private var operation: MediaOperation?
    let music = MusicInboxJob()
    let queue = SpotifyQueueJob()
    var showQueue = false
    let set = DJSetJob()
    private(set) var output: URL?
    private(set) var message: String?
    private(set) var failed = false
    /// A link from `sjel://media?url=…`. The Video tab takes it and clears it; nothing downloads
    /// until Save Video.
    var sharedLink: String?
    var running: Bool { operation != nil }

    func start(_ plan: MediaPlan) {
        guard !running else { return }
        let job = MediaOperation()
        let backend = Bundle.main.url(forResource: "music", withExtension: nil)
        operation = job
        output = nil
        failed = false
        message = plan.kind == .audio ? "Preparing tagged audio…" : "Saving video…"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try MediaWorker.save(plan, musicScript: backend, operation: job) }
            }.value
            switch result {
            case .success(let file):
                output = file
                message = "Saved \(file.lastPathComponent)"
            case .failure(let error) where error is CancellationError:
                message = "Cancelled. No output file was published."
            case .failure(let error):
                message = error.localizedDescription
                failed = true
            }
            operation = nil
        }
    }

    func cancel() {
        guard let operation else { return }
        operation.cancel()
        message = "Stopping the current job…"
    }
}

struct MediaView: View {
    let job: MediaJob

    private enum Source: String, CaseIterable, Identifiable {
        case link = "Link", file = "Local File"
        var id: Self { self }
    }

    private enum MediaMode: String, CaseIterable, Identifiable {
        case video = "Video"
        case audioFile = "Audio File"
        case music = "Playlist"
        case set = "DJ Set"
        case queue = "Spotify Queue"
        var id: Self { self }
    }

    @State private var mode = MediaMode.video
    private var kind: MediaKind { mode == .video ? .video : .audio }
    @State private var source = Source.link
    @State private var link = ""
    @State private var file: URL?
    @State private var destination = URL.downloadsDirectory
    @State private var destinationChosen = false
    @State private var name = ""
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var choosingFile = false
    @State private var choosingDestination = false
    @State private var pickerError: String?

    private var videoLink: VideoLink? {
        kind == .video && source == .link ? try? VideoLink(link) : nil
    }

    /// A folder you picked wins. Otherwise the link's site decides: Instagram saves to Movies/Reels.
    private var folder: URL {
        destinationChosen ? destination : videoLink?.site.defaultFolder ?? destination
    }

    private var plan: Result<MediaPlan, any Error>? {
        let input: MediaInput
        switch source {
        case .link:
            guard !link.isEmpty else { return nil }
            input = .link(link)
        case .file:
            guard let file else { return nil }
            input = .file(file)
        }
        let stem = !name.isEmpty ? name : kind == .audio ? title : videoLink?.name ?? ""
        return Result {
            try MediaPlan(kind: kind, input: input, destination: folder, name: stem,
                          title: title, artist: artist, album: album)
        }
    }

    var body: some View {
        Form {
            switch mode {
            case .music:
                MusicInboxSections(job: job.music)
            case .set:
                DJSetSections(job: job.set)
            case .queue:
                SpotifyQueueSections(job: job.queue)
            case .video, .audioFile:
                fileSections
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 640, minHeight: 530)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Media tool", selection: $mode) {
                    ForEach(MediaMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(job.running || job.music.busy || job.set.busy)
            }
        }
        .onAppear {
            if job.showQueue {
                job.showQueue = false
                mode = .queue
            } else {
                takeSharedLink()
            }
        }
        .onChange(of: job.sharedLink) { takeSharedLink() }
    }

    private func takeSharedLink() {
        guard let shared = job.sharedLink, !job.running else { return }
        job.sharedLink = nil
        mode = .video
        source = .link
        link = shared
        name = ""
    }

    @ViewBuilder private var fileSections: some View {
            Section {
                Picker("Source", selection: $source) {
                    ForEach(Source.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if source == .link {
                    TextField("Link", text: $link, prompt: Text(kind == .video ? "YouTube or Instagram link" : "https://www.youtube.com/watch?v=…"))
                    Text("Only save media you’re allowed to download. Sjel doesn’t sign in or use browser cookies.")
                        .foregroundStyle(SjelText.secondary).font(.callout)
                } else {
                    LabeledContent("File") {
                        Button(file?.lastPathComponent ?? "Choose or drop a file…", systemImage: "doc") { choosingFile = true }
                            .fileImporter(isPresented: $choosingFile,
                                          allowedContentTypes: kind == .audio ? [.audio, .movie] : [.movie]) { result in
                                handlePicker(result, destination: false)
                            }
                    }.dropDestination(for: URL.self) { files, _ in
                        guard files.count == 1, let file = files.first, file.isFileURL, !job.running else { return false }
                        return selectFile(file)
                    }
                }
            } header: { Text("Source") }
            .disabled(job.running)

            Section {
                if kind == .audio {
                    TextField("Track title", text: $title)
                    TextField("Artist (optional)", text: $artist)
                    TextField("Album (optional)", text: $album)
                }
                TextField(kind == .audio || source == .link ? "File name (optional)" : "File name", text: $name,
                          prompt: Text(kind == .audio ? "Uses the track title if blank"
                                       : source == .link ? "Uses the site and video ID if blank" : "Without the extension"))
                LabeledContent("Destination") {
                    Button(folder.lastPathComponent, systemImage: "folder") { choosingDestination = true }
                        .help(folder.path)
                        .fileImporter(isPresented: $choosingDestination, allowedContentTypes: [.folder]) { result in
                            handlePicker(result, destination: true)
                        }
                }
                if let plan, let preview = try? plan.get() {
                    LabeledContent("Output file", value: preview.output.lastPathComponent)
                }
            } header: { Text("Output") }
            .disabled(job.running)

            Section {
                if let pickerError {
                    Label(pickerError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if let plan, case .failure(let error) = plan, !job.running {
                    Text(error.localizedDescription).foregroundStyle(SjelText.secondary)
                }
                HStack {
                    Button(kind == .audio ? "Prepare Audio" : "Save Video") {
                        if let plan, let preview = try? plan.get() { job.start(preview) }
                    }.buttonStyle(.glassProminent)
                        .disabled(job.running || (try? plan?.get()) == nil)
                    if job.running {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { job.cancel() }
                    }
                    if let output = job.output {
                        Button("Show in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([output])
                        }
                    }
                }
                if let message = job.message {
                    Text(message).foregroundStyle(job.failed ? .red : .secondary).textSelection(.enabled)
                }
                Text("No overwrites or automatic imports into Music. Nothing is fetched until you click Save or Prepare.")
                    .font(.callout).foregroundStyle(SjelText.secondary)
            }
    }

    private func handlePicker(_ result: Result<URL, any Error>, destination isDestination: Bool) {
        switch result {
        case .success(let url):
            if isDestination {
                do {
                    try MediaPlan.checkFileArea(url)
                    destination = url
                    destinationChosen = true
                    pickerError = nil
                } catch { pickerError = error.localizedDescription }
            } else { _ = selectFile(url) }
        case .failure(let error): pickerError = error.localizedDescription
        }
    }

    private func selectFile(_ url: URL) -> Bool {
        do {
            try MediaPlan.checkFileArea(url)
            file = url
            let label = url.deletingPathExtension().lastPathComponent
            if title.isEmpty { title = label }
            if name.isEmpty && kind == .video { name = label }
            pickerError = nil
            return true
        } catch {
            pickerError = error.localizedDescription
            return false
        }
    }
}
