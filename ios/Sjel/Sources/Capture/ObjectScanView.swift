import os
import RealityKit
import RoomsKit
import SjelKit
import SwiftUI

/// Object Capture of one item: guided photo capture, then on-device reconstruction to USDZ.
/// The model goes to `Atlas/Items/Assets/<item>/<item> <day>.usdz`, where the
/// item finds it. On iPhone, reconstruction supports the reduced detail level only, so the photos stay
/// in `CaptureStore` for a better model on the Mac.
struct ObjectScanView: View {
    let item: String
    @Environment(Vault.self) var vault
    @Environment(\.dismiss) private var dismiss
    @State private var model = ObjectScanModel()

    var body: some View {
        ZStack(alignment: .bottom) {
            if let session = model.session, model.phase == .capture {
                ObjectCaptureView(session: session).ignoresSafeArea()
            } else {
                Color(.systemBackground).ignoresSafeArea()
            }
            GlassEffectContainer(spacing: 12) {
                VStack(spacing: 12) {
                    Text(model.status).font(.subheadline).multilineTextAlignment(.center)
                        .padding(12).frame(maxWidth: .infinity)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    if let progress = model.progress { ProgressView(value: progress) }
                    controls
                }
            }.padding()
        }
        .navigationTitle(item)
        .navigationBarTitleDisplayMode(.inline)
        .holdsNavigation()
        .task { model.configure(item: item, vault: vault); model.start() }
        .onDisappear { model.cancel() }
    }

    @ViewBuilder private var controls: some View {
        switch model.phase {
        case .capture:
            switch model.session?.state {
            case .ready:
                Button("Detect object") { _ = model.session?.startDetecting() }.buttonStyle(.sjelProminent)
            case .detecting:
                Button("Start capture") { model.session?.startCapturing() }.buttonStyle(.sjelProminent)
            case .capturing:
                HStack {
                    if model.session?.userCompletedScanPass == true {
                        Button("Another pass") { model.session?.beginNewScanPass() }.buttonStyle(.glass)
                    }
                    Button("Finish") { model.session?.finish() }.buttonStyle(.sjelProminent)
                }
            default:
                EmptyView()
            }
        case .reconstructing:
            EmptyView()
        case .saveFailed:
            HStack(spacing: 12) {
                Button("Close", role: .cancel) {
                    model.discardPendingModel()
                    dismiss()
                }
                .buttonStyle(.glass)
                Button("Retry Save") {
                    Task { await model.retrySave() }
                }
                .buttonStyle(.sjelProminent)
            }
        case .done:
            Button("Close") { dismiss() }.buttonStyle(.sjelProminent)
        }
    }
}

@MainActor @Observable
final class ObjectScanModel {
    enum Phase { case capture, reconstructing, saveFailed, done }
    struct PendingModel: Sendable {
        let name: String
        let url: URL
        let day: String
        let dimensionsCM: (width: Int, depth: Int, height: Int)?
    }

    var session: ObjectCaptureSession?
    var phase = Phase.capture
    var status = "Place the item on a plain surface with space around it."
    var progress: Double?
    private var work: URL?
    private var images: URL?
    var pendingModel: PendingModel?
    private var stateTask: Task<Void, Never>?
    private var photogrammetrySession: PhotogrammetrySession?
    private var item = ""
    private weak var vault: Vault?
    private let store: CaptureStore

    init(store: CaptureStore = .phone) { self.store = store }

    func configure(item: String, vault: Vault) { self.item = item; self.vault = vault }

    func start() {
        guard ObjectCaptureSession.isSupported else { status = "Object Capture needs an iPhone with LiDAR."; phase = .done; return }
        let images: URL, checkpoint: URL
        do {
            (images, checkpoint) = try makeWorkFolder()
        } catch { status = error.localizedDescription; phase = .done; return }
        var config = ObjectCaptureSession.Configuration()
        config.checkpointDirectory = checkpoint
        let session = ObjectCaptureSession()
        session.start(imagesDirectory: images, configuration: config)
        self.session = session
        stateTask?.cancel()
        stateTask = Task { [weak self] in
            for await state in session.stateUpdates {
                guard !Task.isCancelled, let self else { return }
                switch state {
                case .ready: self.status = "Point at the item, then tap Detect object."
                case .detecting: self.status = "Adjust the box around the item, then tap Start capture."
                case .capturing: self.status = "Walk slowly around the item. Finish after one or more passes."
                case .finishing: self.status = "Finishing the capture…"
                case .completed: await self.reconstruct(images: images, checkpoint: checkpoint)
                case .failed(let error): self.endWithoutModel("Capture failed: \(Self.sentence(error))")
                default: break
                }
            }
        }
    }

    func makeWorkFolder() throws -> (images: URL, checkpoint: URL) {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("capture-\(UUID().uuidString)", isDirectory: true)
        let images = work.appendingPathComponent("Images", isDirectory: true)
        let checkpoint = work.appendingPathComponent("Checkpoint", isDirectory: true)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: checkpoint, withIntermediateDirectories: true)
        self.work = work
        self.images = images
        return (images, checkpoint)
    }

    /// Called when the screen goes away. A model that is being built keeps building and saves,
    /// so leaving the screen never throws away a finished capture. Only an unfinished capture loses its photos.
    func cancel() {
        guard phase != .reconstructing else { return }
        stateTask?.cancel()
        stateTask = nil
        if phase == .capture {
            if case .completed = session?.state { _ = keepPhotos() } else { session?.cancel() }
        }
        session = nil
        if phase != .done {
            discardPendingModel()
        }
    }

    func retrySave() async {
        // A second tap must not save twice.
        guard phase != .reconstructing else { return }
        phase = .reconstructing
        status = "Saving…"
        await savePendingModel()
    }

    func discardPendingModel() {
        if let work {
            try? FileManager.default.removeItem(at: work)
            self.work = nil
        }
        pendingModel = nil
        phase = .done
    }

    /// Ends the scan when there is no model to save. The Mac can still build one from the photos.
    private func endWithoutModel(_ reason: String) {
        status = reason + keepPhotos()
        discardPendingModel()
    }

    func reconstruct(images: URL, checkpoint: URL) async {
        guard let work else { return }
        // Creating a session on unsupported hardware traps instead of throwing.
        guard PhotogrammetrySession.isSupported else {
            endWithoutModel("This iPhone cannot build the 3D model.")
            return
        }
        phase = .reconstructing
        session = nil
        status = "Building the 3D model on the iPhone. Keep the app open."
        progress = 0
        do {
            var config = PhotogrammetrySession.Configuration()
            config.checkpointDirectory = checkpoint
            let photogrammetry = try PhotogrammetrySession(input: images, configuration: config)
            self.photogrammetrySession = photogrammetry
            defer { self.photogrammetrySession = nil }
            let day = scanDay()
            let name = "\(item) \(day).usdz"
            let out = work.appendingPathComponent(name)
            try photogrammetry.process(requests: [.modelFile(url: out)])
            for try await output in photogrammetry.outputs {
                switch output {
                case .requestProgress(_, let fraction): progress = fraction
                case .requestError(_, let error): throw error
                case .processingComplete:
                    let dims = await Self.measureUSDZ(at: out)
                    pendingModel = PendingModel(name: name, url: out, day: day, dimensionsCM: dims)
                default: break
                }
            }
        } catch {
            progress = nil
            endWithoutModel("Could not build the model: \(Self.sentence(error))")
            return
        }
        progress = nil
        await savePendingModel()
    }

    private func savePendingModel() async {
        guard let pending = pendingModel, let vault else {
            endWithoutModel("The model was not saved.")
            return
        }
        // Before the web app is asked, because leaving the screen meanwhile deletes the temporary folder.
        let photos = keepPhotos()
        do {
            let folder = "Atlas/Items/Assets/\(item)"
            let files = try vault.files
            // Retry Save finds the model that the first try stored.
            let name = try await Task.detached { try files.storeNew(pending.url, named: pending.name, in: folder, reusingSame: true) }.value
            var dimSummary = "", size: [String: RecordValue] = [:]
            if let dims = pending.dimensionsCM {
                size = ["width_cm": .text(String(dims.width)), "depth_cm": .text(String(dims.depth)), "height_cm": .text(String(dims.height))]
                dimSummary = " (\(dims.width) × \(dims.depth) × \(dims.height) cm)"
            }
            await vault.gear.load()
            if let known = vault.gear.item(named: item) {
                try await vault.gear.change(known, size)
            } else {
                try await vault.gear.add(NewItem(name: item, status: "owned", category: "other"), day: pending.day, more: size)
            }
            status = "Saved to \(folder)/\(name)\(dimSummary).\(photos)"
            discardPendingModel()
        } catch {
            // Retry Save needs only the model.
            status = "Could not save: \(Self.sentence(error))\(photos)"
            phase = .saveFailed
        }
    }

    /// The error text with a closing full stop, because another sentence can follow.
    private static func sentence(_ error: any Error) -> String {
        let text = error.localizedDescription
        return text.hasSuffix(".") ? text : text + "."
    }

    /// Moves the photos out of the temporary folder, once. A failure never undoes the saved model.
    private func keepPhotos() -> String {
        guard let images else { return "" }
        do {
            let count = try store.keepItemPhotos(images, item: item, stamp: scanStamp())
            self.images = nil
            return count > 0 ? " \(count) photos kept on this iPhone." : ""
        } catch {
            Logger(subsystem: "io.github.larsboes.sjel", category: "item-capture")
                .error("Could not keep the item photos: \(error.localizedDescription)")
            return " The photos could not be kept."
        }
    }

    /// Reads the reconstructed USDZ's visual bounding box in centimetres (`width >= depth`, `height`).
    private static func measureUSDZ(at url: URL) async -> (width: Int, depth: Int, height: Int)? {
        guard let entity = try? await Entity(contentsOf: url) else { return nil }
        let extents = entity.visualBounds(relativeTo: nil).extents
        let xCM = Int((extents.x * 100).rounded())
        let yCM = Int((extents.y * 100).rounded())
        let zCM = Int((extents.z * 100).rounded())
        let w = max(xCM, zCM)
        let d = min(xCM, zCM)
        guard w >= 1, d >= 1, yCM >= 1 else { return nil }
        return (width: w, depth: d, height: yCM)
    }
}
