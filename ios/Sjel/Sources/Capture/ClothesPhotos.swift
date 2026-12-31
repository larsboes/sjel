import AVKit
import RoomsKit
import RoomsUI
import SjelKit
import SwiftUI

/// Photographs one piece of clothing after the other. The app names the piece, so nothing needs a search or a name.
@MainActor @Observable
final class ClothesPhotos: Identifiable {
    struct Shot {
        let whole: UIImage
        /// Nil when nothing could be cut out.
        let cutout: UIImage?
    }
    typealias Save = @MainActor (GearItem, Data) async throws -> Void

    let camera: CaptureCamera
    private(set) var queue: [GearItem]
    private(set) var shot: Shot?
    private(set) var isLooking = false
    private(set) var saved = 0
    private(set) var problem: String?
    var usesCutout = true
    /// Shorter than a camera photo. A card and a full page need no more.
    private nonisolated static let longestSide: CGFloat = 1600
    @ObservationIgnored private let cutOut: @Sendable (UIImage) async -> UIImage?
    @ObservationIgnored private let save: Save
    /// The saves run one after the other, while the next piece is in front of the camera.
    @ObservationIgnored private var saving: Task<Void, Never>?

    init(_ queue: [GearItem], camera: CaptureCamera = CaptureCamera(), cutOut: @escaping @Sendable (UIImage) async -> UIImage?, save: @escaping Save) {
        (self.queue, self.camera, self.cutOut, self.save) = (queue, camera, cutOut, save)
    }

    var piece: GearItem? { queue.first }
    var shown: UIImage? { shot.map { usesCutout ? $0.cutout ?? $0.whole : $0.whole } }

    func look(at photo: Data) async {
        guard piece != nil, !isLooking else { return }
        (isLooking, problem) = (true, nil)
        defer { isLooking = false }
        guard let whole = await Task.detached(operation: { Self.small(photo) }).value else { return report("The photo could not be read. Take it again.") }
        shot = Shot(whole: whole, cutout: await cutOut(whole))
        usesCutout = shot?.cutout != nil
    }

    func report(_ text: String) { problem = text }
    func retake() { (shot, problem) = (nil, nil) }

    /// The piece keeps its symbol and comes again in the next run.
    func skip() {
        guard !queue.isEmpty else { return }
        retake()
        queue.removeFirst()
    }

    func keep() {
        guard let piece, let data = shown?.jpegData(compressionQuality: 0.88) else { return }
        skip()
        let before = saving
        saving = Task {
            await before?.value
            do {
                try await save(piece, data)
                saved += 1
            } catch {
                // It comes last, so the run can go on.
                queue.append(piece)
                problem = "\(piece.name) was not saved: \(error.localizedDescription)"
            }
        }
    }

    /// Waits for the saves.
    func settle() async { await saving?.value }

    private nonisolated static func small(_ photo: Data) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide, kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source = CGImageSourceCreateWithData(photo as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

struct ClothesPhotosView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let photos: ClothesPhotos
    @State private var shots = 0
    private var camera: CaptureCamera { photos.camera }

    private var needsCamera: Bool { photos.piece != nil && photos.shot == nil && scenePhase == .active }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .safeAreaInset(edge: .bottom, spacing: 0) { if photos.piece != nil { controls } }
            .navigationTitle("Photos of Clothes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.accessibilityIdentifier("clothes.close") } }
            .environment(\.colorScheme, .dark)
            .animation(reduceMotion ? nil : .smooth, value: photos.shot == nil)
            .animation(reduceMotion ? nil : .smooth, value: photos.piece?.id)
            .onCameraCaptureEvent(isEnabled: needsCamera && camera.state == .running) { if $0.phase == .ended { take() } }
            .sensoryFeedback(.impact, trigger: shots)
            .sensoryFeedback(.success, trigger: photos.saved)
            .task(id: needsCamera) { if needsCamera { await camera.start() } else { camera.stop() } }
            .onDisappear { camera.stop() }
    }

    @ViewBuilder private var content: some View {
        if photos.piece == nil {
            ContentUnavailableView("All Done", systemImage: "checkmark.circle", description: Text(photos.problem ?? doneText))
                .accessibilityIdentifier("clothes.done")
        } else if let image = photos.shown {
            Image(uiImage: image).resizable().scaledToFit()
                .clipShape(.rect(cornerRadius: SjelRadius.card, style: .continuous))
                .padding(SjelSpacing.l)
                .transition(.blurReplace)
                .accessibilityLabel(photos.usesCutout ? "The piece without its background" : "The whole photo")
        } else {
            CameraViewfinder(camera: camera)
        }
    }

    private var doneText: String { photos.saved == 0 ? "No photo was added." : "\(sjelCount(photos.saved, "photo")) added." }

    private var controls: some View {
        VStack(spacing: SjelSpacing.m) {
            if let piece = photos.piece {
                VStack(spacing: SjelSpacing.xs) {
                    Text(piece.name).font(.title3.weight(.semibold)).multilineTextAlignment(.center).lineLimit(2)
                        .accessibilityIdentifier("clothes.piece")
                    Text(detail(piece)).font(.subheadline).foregroundStyle(photos.problem == nil ? AnyShapeStyle(SjelText.secondary) : AnyShapeStyle(.orange))
                        .multilineTextAlignment(.center).lineLimit(3)
                }
                .id(piece.id).transition(.blurReplace)
            }
            if photos.shot == nil { cameraButtons } else { choice }
        }
        .padding(.horizontal, SjelSpacing.l)
        .padding(.vertical, SjelSpacing.m)
        .frame(maxWidth: .infinity)
        .background(.black)
        // Larger text would leave no room for the picture.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func detail(_ piece: GearItem) -> String {
        if let problem = photos.problem { return problem }
        if photos.isLooking { return "Cutting it out…" }
        if let shot = photos.shot, shot.cutout == nil { return "It could not be cut out. A plain floor of another colour helps." }
        let left = photos.queue.count == 1 ? "The last one" : "\(photos.queue.count) to go"
        let color = piece.color.replacing("-", with: " ")
        return ([piece.brand, color.prefix(1).uppercased() + color.dropFirst()].filter { !$0.isEmpty } + [left]).joined(separator: " · ")
    }

    private var cameraButtons: some View {
        HStack {
            Color.clear.frame(width: 72, height: 1)
            Spacer()
            ShutterButton(camera: camera, take: take).disabled(photos.isLooking)
            Spacer()
            Button("Skip", action: photos.skip).font(.body.weight(.semibold)).frame(width: 72).frame(minHeight: 44).contentShape(.rect)
                .buttonStyle(.plain).foregroundStyle(.white).disabled(photos.isLooking).accessibilityIdentifier("clothes.skip")
        }
    }

    private var choice: some View {
        GlassEffectContainer {
            HStack(spacing: SjelSpacing.s) {
                Button("Retake", systemImage: "arrow.counterclockwise", action: photos.retake).buttonStyle(.glass).accessibilityIdentifier("clothes.retake")
                if photos.shot?.cutout != nil {
                    Button(photos.usesCutout ? "Whole Photo" : "Cut Out", systemImage: photos.usesCutout ? "photo" : "scissors") { photos.usesCutout.toggle() }
                        .labelStyle(.iconOnly).buttonStyle(.glass).accessibilityIdentifier("clothes.cutout")
                }
                Button("Keep", systemImage: "checkmark", action: photos.keep).foregroundStyle(SjelText.onAccent).buttonStyle(.glassProminent).accessibilityIdentifier("clothes.keep")
            }
            .controlSize(.large).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(minHeight: 74)
    }

    private func take() {
        Task {
            do {
                guard let photo = try await camera.take() else { return }
                shots += 1
                await photos.look(at: photo)
            } catch { photos.report("No photo was taken: \(error.localizedDescription)") }
        }
    }
}

extension ClothesPhotos {
    /// Saves into the vault, beside the older photos of the piece.
    convenience init(_ queue: [GearItem], vault: Vault) {
        var camera = CaptureCamera()
        var cutOut: @Sendable (UIImage) async -> UIImage? = { GearItemAnalyzer.productPhoto(from: $0) }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") { (camera, cutOut) = (CaptureFixture.camera(), { CaptureFixture.cutout($0) }) }
        #endif
        self.init(queue, camera: camera, cutOut: cutOut) { [vault] piece, photo in
            let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jpg")
            try photo.write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let files = try vault.files
            try files.verify(await files.addPhoto(file, to: piece, gear: vault.gear))
        }
    }
}
