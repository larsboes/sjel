import AVKit
import PhotosUI
import RealityKit
import RoomPlan
import RoomsKit
import SjelKit
import SwiftUI
import VisionKit

/// What this iPhone can scan in 3D.
struct ScanSupport {
    let rooms: Bool
    let items: Bool
    @MainActor static var here: ScanSupport {
        #if DEBUG
        // Shows the buttons in a UI test. The Simulator cannot scan.
        if ProcessInfo.processInfo.arguments.contains("--ui-lidar") { return ScanSupport(rooms: true, items: true) }
        #endif
        return ScanSupport(rooms: RoomCaptureSession.isSupported, items: ObjectCaptureSession.isSupported)
    }
}

/// The one capture screen. The camera opens at once, each photo goes to the tray, and Sjel sorts it in the background.
struct CaptureView: View {
    private enum Page: Hashable { case review, room(String), chooseItem, item(String) }

    @Environment(Vault.self) private var vault
    @Environment(\.scenePhase) private var scenePhase
    let tray: CaptureTray
    let camera: CaptureCamera
    let flats: [String]
    let support: ScanSupport
    @State private var page: Page?
    @State private var picked: [PhotosPickerItem] = []
    @State private var isScanningDocument = false
    @State private var shots = 0
    @State private var problem: String?

    var body: some View {
        CameraViewfinder(camera: camera)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .safeAreaInset(edge: .bottom, spacing: 0) { controls }
            .navigationTitle("Photo & Scan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationDestination(item: $page) { page in
                switch page {
                case .review: CaptureReviewView(tray: tray)
                case .room(let flat): RoomScanView(flat: flat)
                case .chooseItem: ScanItemPicker(items: tray.items.map(\.name)) { self.page = .item($0) }
                case .item(let name): ObjectScanView(item: name)
                }
            }
            .sheet(isPresented: $isScanningDocument) {
                DocumentScanner { pages in Task { await tray.addDocument(pages) } }.ignoresSafeArea()
            }
            .onChange(of: picked) { _, items in load(items) }
            .onCameraCaptureEvent(isEnabled: page == nil && camera.state == .running) { event in
                if event.phase == .ended { take() }
            }
            .sensoryFeedback(.impact, trigger: shots)
            .task { await tray.open(vault.gear) }
            // A room or item scan needs the camera for itself.
            .task(id: "\(page == nil && !isScanningDocument)|\(scenePhase == .active)") {
                if page == nil, !isScanningDocument, scenePhase == .active { await camera.start() } else { camera.stop() }
            }
            .onDisappear { camera.stop() }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: SjelSpacing.m) {
            status
            guidedModes
            if !support.rooms, !support.items {
                Text("Room and 3D scans need an iPhone with LiDAR.").font(.footnote).foregroundStyle(SjelText.secondary)
                    .multilineTextAlignment(.center)
            }
            HStack {
                PhotosPicker(selection: $picked, maxSelectionCount: 50, matching: .images) {
                    Image(systemName: "photo.on.rectangle").font(.title2).dynamicTypeSize(...DynamicTypeSize.xxLarge).frame(width: 56, height: 56).contentShape(.circle)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Add photos from the library")
                .accessibilityIdentifier("capture.library")
                Spacer()
                ShutterButton(camera: camera, take: take)
                Spacer()
                review
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, SjelSpacing.l)
        .padding(.vertical, SjelSpacing.m)
        .frame(maxWidth: .infinity)
        .background(.black)
        .environment(\.colorScheme, .dark)
        // Larger text would leave no room for the picture.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var status: some View {
        Text(statusText)
            .font(.subheadline)
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("capture.status")
    }

    /// The latest photo in words. A guess is worded as a guess.
    private var statusText: String {
        if let problem = problem ?? (tray.notice?.isProblem == true ? tray.notice?.text : nil) { return problem }
        guard let last = tray.drafts.last else { return "Photograph anything: an item, a shelf, a document or a code." }
        guard let found = last.recognition else { return "Looking at the photo…" }
        if last.nothingRecognized { return "Nothing recognized. The photo is kept." }
        let what = last.name.isEmpty ? last.kind.title : last.name
        return found.kind == .shelf && !found.parts.isEmpty ? "Looks like a shelf with \(found.parts.count) items" : "Looks like: \(what)"
    }

    private var guidedModes: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer {
                HStack(spacing: SjelSpacing.s) {
                    if support.rooms { roomButton }
                    if support.items {
                        Button { page = .chooseItem } label: { mode("3D Item", "arkit") }
                            .disabled(vault.root == nil)
                    }
                    if VNDocumentCameraViewController.isSupported {
                        Button { isScanningDocument = true } label: { mode("Document", "doc.viewfinder") }
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .defaultScrollAnchor(.center, for: .alignment)
    }

    @ViewBuilder private var roomButton: some View {
        if flats.count == 1 {
            Button { page = .room(flats[0]) } label: { mode("Room", "cube.transparent").accessibilityLabel("Scan Room") }
        } else {
            Menu {
                if flats.isEmpty { Text("Add a flat under Areas/Housing in the vault first.") }
                ForEach(flats, id: \.self) { flat in Button(flat) { page = .room(flat) } }
            } label: { mode("Room", "cube.transparent").accessibilityLabel("Scan Room") }
        }
    }

    private func mode(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var review: some View {
        let count = tray.drafts.count
        return Button { page = .review } label: {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let last = tray.drafts.last {
                        DraftPhoto(file: last.leadFile, store: tray.store, pixels: 200)
                    } else {
                        Image(systemName: "tray").font(.title2)
                    }
                }
                .frame(width: 56, height: 56)
                .background(.white.opacity(0.14))
                .clipShape(.rect(cornerRadius: SjelRadius.inset))
                if count > 0 {
                    Text("\(count)").font(.footnote.weight(.bold)).monospacedDigit()
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .foregroundStyle(SjelText.onAccent)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Color.accentColor, in: .capsule)
                        .offset(x: 8, y: -8)
                }
            }
        }
        .disabled(count == 0 && tray.notice == nil)
        .accessibilityLabel(count == 0 ? "Review, no photos" : "Review \(sjelCount(count, "photo"))")
        .accessibilityIdentifier("capture.review")
    }

    // MARK: Actions

    private func take() {
        Task {
            do {
                guard let photo = try await camera.take() else { return }
                shots += 1
                problem = nil
                await tray.add(photo)
            } catch {
                problem = "No photo was taken: \(error.localizedDescription)"
            }
        }
    }

    private func load(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        picked = []
        Task {
            var failed = 0
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self) { await tray.add(data) } else { failed += 1 }
            }
            problem = failed == 0 ? nil : "\(failed) of \(items.count) photos could not be loaded from the library."
        }
    }
}

/// The live picture of the camera, or why there is none.
struct CameraViewfinder: View {
    @Environment(\.openURL) private var openURL
    let camera: CaptureCamera

    var body: some View {
        switch camera.state {
        case .starting:
            ProgressView().tint(.white).accessibilityLabel("Starting the camera")
        case .running:
            preview.accessibilityLabel("Camera").overlay {
                Color.white.opacity(camera.isTaking ? 0.35 : 0).allowsHitTesting(false).accessibilityHidden(true)
            }
        case .denied:
            message("Sjel may not use the camera", detail: "Allow it in Settings, or add photos from the library.") {
                Button("Open Settings") { URL(string: UIApplication.openSettingsURLString).map { openURL($0) } }.buttonStyle(.glass)
            }
        case .unavailable(let reason):
            message("No camera", detail: reason) { EmptyView() }
        }
    }

    @ViewBuilder private var preview: some View {
        #if DEBUG
        if let sample = camera.sample {
            Color.clear.overlay { Image(uiImage: sample).resizable().scaledToFill() }.clipped()
        } else {
            CameraPreview(device: camera.device).ignoresSafeArea(edges: .top)
        }
        #else
        CameraPreview(device: camera.device).ignoresSafeArea(edges: .top)
        #endif
    }

    private func message(_ title: String, detail: String, @ViewBuilder action: () -> some View) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "camera")
        } description: {
            Text(detail)
        } actions: { action() }
            .environment(\.colorScheme, .dark)
    }
}

struct ShutterButton: View {
    let camera: CaptureCamera
    let take: () -> Void

    var body: some View {
        Button(action: take) {
            Circle().fill(.white).frame(width: 64, height: 64)
                .padding(5)
                .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                .contentShape(.circle)
        }
        .disabled(camera.state != .running)
        .opacity(camera.state == .running ? 1 : 0.35)
        .accessibilityLabel("Take photo")
        .accessibilityIdentifier("capture.shutter")
    }
}

/// A stored photo, decoded small and off the main actor.
struct DraftPhoto: View {
    let file: String?
    let store: CaptureDraftStore
    let pixels: Int
    var isFitted = false
    @State private var image: UIImage?

    var body: some View {
        Group {
            if isFitted, let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Color.clear.overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }.clipped()
            }
        }
        .accessibilityHidden(true)
        .task(id: file) {
            guard let url = file.map(store.url) else { return image = nil }
            image = await Task.detached { [pixels] in PhotoFile.image(at: url, maxPixels: pixels) }.value
        }
    }
}

/// Chooses the item for a 3D scan. A new item gets a dated name that can be changed later.
private struct ScanItemPicker: View {
    let items: [String]
    let choose: (String) -> Void
    @State private var search = ""

    var body: some View {
        List {
            Button { choose("Item \(scanStamp().replacingOccurrences(of: "_", with: " "))") } label: {
                SjelRow("New Item", detail: "Gets a dated name. Rename it later in Obsidian.", systemImage: "plus")
            }
            Section("Existing items") {
                ForEach(items.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { item in
                    Button(item) { choose(item) }
                }
            }
        }
        .foregroundStyle(.primary)
        .searchable(text: $search, prompt: "Find an item")
        .navigationTitle("3D Item")
        .navigationBarTitleDisplayMode(.inline)
    }
}
