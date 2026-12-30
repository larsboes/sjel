import AppKit
import RealityKit
import Spatial
import SjelKit
import SwiftUI
import simd

/// Native macOS RealityKit 3D viewer for `room.usdz`, `structure.usdz`, and reconstructed item `.usdz` files.
/// Supports smooth drag-to-orbit, scroll/pinch zoom, Reset Camera, translucent 3D furniture clearance
/// placement overlays, and detected-furniture highlight markers. A room can also show its trained splat,
/// the owner's item models, and a view from inside.
struct Room3DViewer: View {
    let modelURL: URL
    var placementPreview: PlacementPreviewBox? = nil
    var placementModelURL: URL? = nil
    var additionalPlacements: [PlacementPreviewBox] = []
    var highlightedObject: DetectedObjectVolume? = nil
    var highlightedLabel: String? = nil
    var splat: RoomSplat? = nil
    var ownItems: [OwnItemPlacement] = []
    /// Offers the view from inside. It makes sense for a room, not for a single item.
    var isRoom = false

    private static let defaultYaw: Float = 0.65
    private static let defaultPitch: Float = 0.58
    private static let defaultDistance: Float = 4.2
    private static let minDistance: Float = 1.2
    private static let maxDistance: Float = 12.0
    private static let minPitch: Float = 0.08
    private static let maxPitch: Float = 1.48

    private enum SplatState: Equatable {
        case none
        case loading
        case ready(note: String?)
        case failed(String)
    }

    @AppStorage("rooms.displayMode") private var preferredMode = RoomDisplayMode.photoreal
    @State private var scene = RoomScene()
    @State private var splatState = SplatState.none
    @State private var inside = false
    @State private var lastLook: CGSize?
    @State private var failedItems: [String] = []
    @FocusState private var focused: Bool
    @State private var yaw: Float = Self.defaultYaw
    @State private var pitch: Float = Self.defaultPitch
    @State private var distance: Float = Self.defaultDistance
    @State private var dragStart: (yaw: Float, pitch: Float)?
    @State private var pinchStartDistance: Float?
    @State private var loading = true
    @State private var loadError: String?

    var body: some View {
        ZStack {
            RealityView { content in
                scene.install(in: &content)
                updateScene()
            } update: { _ in
                updateScene()
            }
            .background(
                LinearGradient(
                    colors: [Color(nsColor: .windowBackgroundColor), Color.primary.opacity(0.06)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay {
                ScrollWheelZoomCatcher { deltaY in
                    applyScrollZoom(deltaY: deltaY)
                }
                .allowsHitTesting(false)
            }
            .onGeometryChange(for: CGSize.self, of: \.size) { scene.resize($0) }
            .gesture(dragGesture)
            .simultaneousGesture(magnifyGesture)
            .focusable(isRoom)
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(phases: .all) { handle($0) }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { scene.held = [] }
            }

            if loading {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Loading 3D model…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(SjelSpacing.l)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
            } else if let loadError {
                VStack(spacing: 6) {
                    Image(systemName: "cube.transparent")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Could not load 3D model")
                        .font(.callout.weight(.medium))
                    Text(loadError)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(SjelSpacing.l)
                .frame(maxWidth: 320)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
            }

            // Top HUD: legend on left, camera controls on right.
            VStack {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: SjelSpacing.s) {
                        displayPicker
                        overlayLegend
                    }
                    Spacer()
                    cameraControls
                }
                Spacer()
                VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                    if let sceneNote { hudText(sceneNote) }
                    hudText(inside ? "Drag to look around · W A S D or arrow keys to move · Q and E for height"
                                   : "Drag to orbit · Scroll or pinch to zoom")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(SjelSpacing.m)
        }
        .task(id: modelURL) {
            await loadModel(from: modelURL)
        }
        .task(id: placementModelURL) {
            await scene.loadPlacementModel(from: placementModelURL)
        }
        .task(id: splat) {
            await loadSplat()
        }
        .task(id: ownItems) {
            failedItems = await scene.setOwnItems(ownItems)
        }
    }

    private var displayMode: RoomDisplayMode {
        if case .ready = splatState { preferredMode } else { .model }
    }

    private func updateScene() {
        scene.setMode(displayMode)
        if inside {
            scene.enterRoom()
        } else {
            scene.updateCamera(yaw: yaw, pitch: pitch, distance: distance)
        }
        scene.updateOverlays(placement: placementPreview, additional: additionalPlacements, highlight: highlightedObject)
    }

    @ViewBuilder
    private var displayPicker: some View {
        if case .ready = splatState {
            Picker("Display", selection: $preferredMode) {
                ForEach(RoomDisplayMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Model: RoomPlan. Photoreal: the trained splat. Both: the splat with the RoomPlan outline.")
            .accessibilityLabel("3D display")
            .accessibilityIdentifier("sjel.rooms.displayPicker")
        }
    }

    private var sceneNote: String? {
        let splatNote: String? = switch splatState {
        case .none: nil
        case .loading: "Loading the photoreal view…"
        case .ready(let note): displayMode == .model ? nil : note
        case .failed(let message): "No photoreal view. \(message)"
        }
        let itemNote = failedItems.isEmpty ? nil : "Could not load the model of \(failedItems.formatted())."
        let notes = [splatNote, itemNote].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    private func hudText(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, SjelSpacing.s)
            .padding(.vertical, SjelSpacing.xs)
            .glassEffect(.regular, in: Capsule())
    }

    @ViewBuilder
    private var overlayLegend: some View {
        if placementPreview != nil || highlightedObject != nil {
            VStack(alignment: .leading, spacing: 4) {
                if let preview = placementPreview {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Self.swiftUIColor(for: preview.status))
                            .frame(width: 8, height: 8)
                        Text(preview.label)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                        Text("\(preview.fitCheck.itemWidthCM)×\(preview.fitCheck.itemDepthCM) cm")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if highlightedObject != nil {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 8, height: 8)
                        Text(highlightedLabel ?? "Selected furniture")
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
        }
    }

    private var cameraControls: some View {
        HStack(spacing: 4) {
            if isRoom {
                Toggle(isOn: $inside) {
                    Label("Inside", systemImage: "figure.walk")
                        .font(.callout)
                }
                .toggleStyle(.button)
                .help("Look around from eye height inside the room")
                .accessibilityIdentifier("sjel.rooms.insideToggle")
                .onChange(of: inside) { _, isInside in
                    if isInside { focused = true }
                }

                Divider()
                    .frame(height: 14)
            }

            Button {
                zoom(factor: 0.85)
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .help(inside ? "Move Forward" : "Zoom In")

            Button {
                zoom(factor: 1.18)
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .help(inside ? "Move Back" : "Zoom Out")

            Divider()
                .frame(height: 14)

            Button {
                resetCamera()
            } label: {
                Label("Reset Camera", systemImage: "arrow.counterclockwise")
                    .labelStyle(.titleAndIcon)
                    .font(.callout)
            }
            .help("Reset Camera")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, SjelSpacing.s)
        .padding(.vertical, 5)
        .glassEffect(.regular, in: Capsule())
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if inside {
                    let last = lastLook ?? .zero
                    scene.walk.look(dx: Float(value.translation.width - last.width),
                                    dy: Float(value.translation.height - last.height))
                    lastLook = value.translation
                    return
                }
                if dragStart == nil {
                    dragStart = (yaw, pitch)
                }
                guard let start = dragStart else { return }
                let sensitivity: Float = 0.008
                yaw = start.yaw - Float(value.translation.width) * sensitivity
                pitch = min(max(start.pitch + Float(value.translation.height) * sensitivity, Self.minPitch), Self.maxPitch)
            }
            .onEnded { _ in
                dragStart = nil
                lastLook = nil
            }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard !inside else { return }
                if pinchStartDistance == nil {
                    pinchStartDistance = distance
                }
                guard let start = pinchStartDistance else { return }
                let scale = max(Float(value.magnification), 0.1)
                distance = min(max(start / scale, Self.minDistance), Self.maxDistance)
            }
            .onEnded { _ in
                pinchStartDistance = nil
            }
    }

    /// Movement keys count only in the inside view. The scene moves while a key is down.
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard inside else { return .ignored }
        if press.key == .escape {
            inside = false
            return .handled
        }
        let move: RoomScene.Move
        switch press.key {
        case .upArrow: move = .ahead
        case .downArrow: move = .back
        case .leftArrow: move = .turnLeft
        case .rightArrow: move = .turnRight
        default:
            switch press.key.character.lowercased() {
            case "w": move = .ahead
            case "s": move = .back
            case "a": move = .left
            case "d": move = .right
            case "e": move = .up
            case "q": move = .down
            default: return .ignored
            }
        }
        if press.phase == .up {
            scene.held.remove(move)
        } else if press.modifiers.isDisjoint(with: [.command, .control, .option]) {
            scene.held.insert(move)
        }
        return .handled
    }

    private func applyScrollZoom(deltaY: CGFloat) {
        if inside {
            scene.step(forward: Float(deltaY) * 0.01)
            return
        }
        let factor = Float(exp(-deltaY * 0.015))
        distance = min(max(distance * factor, Self.minDistance), Self.maxDistance)
    }

    private func zoom(factor: Float) {
        if inside {
            scene.step(forward: factor < 1 ? 0.4 : -0.4)
            return
        }
        distance = min(max(distance * factor, Self.minDistance), Self.maxDistance)
    }

    private func resetCamera() {
        scene.resetWalk()
        yaw = Self.defaultYaw
        pitch = Self.defaultPitch
        distance = Self.defaultDistance
    }

    private func loadModel(from url: URL) async {
        loading = true
        loadError = nil
        do {
            let entity = try await Entity(contentsOf: url)
            guard !Task.isCancelled else { return }
            scene.setModel(entity)
            loading = false
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            scene.clearModel()
            loadError = error.localizedDescription
            loading = false
        }
    }

    private func loadSplat() async {
        try? scene.setSplat(nil)
        guard let splat else {
            splatState = .none
            return
        }
        splatState = .loading
        do {
            let start = await splat.startCamera(modelURL: modelURL)
            try Task.checkCancellation()
            let (cloud, refused) = try await Self.showLargest(splat.url, start: start, in: scene)
            var notes: [String] = []
            if cloud.droppedFaint > 0 {
                let total = (cloud.count + cloud.droppedFaint).formatted()
                notes.append("Shows \(cloud.count.formatted()) of \(total) splats. The faintest ones are left out"
                             + (refused ? " because RealityKit did not accept more." : "."))
            }
            if cloud.droppedInvalid > 0 {
                notes.append("\(cloud.droppedInvalid.formatted()) damaged splats are left out.")
            }
            splatState = .ready(note: notes.isEmpty ? nil : notes.joined(separator: " "))
            if isRoom && preferredMode != .model { inside = true }
        } catch {
            guard !Task.isCancelled else { return }
            splatState = .failed(error.localizedDescription)
        }
    }

    /// RealityKit does not publish its splat limit. When it refuses a cloud, half of the splats are tried.
    private static func showLargest(_ url: URL, start: WalkCamera?, in scene: RoomScene) async throws -> (cloud: SplatCloud, refused: Bool) {
        var limit = SplatPLY.defaultLimit
        while true {
            let cloud = try await SplatPLY.load(url, limit: limit)
            try Task.checkCancellation()
            do {
                try scene.setSplat(cloud, start: start)
                return (cloud, limit < SplatPLY.defaultLimit)
            } catch where cloud.count > 100_000 {
                limit = cloud.count / 2
            }
        }
    }

    private static func swiftUIColor(for status: PlacementPreviewBox.Status) -> Color {
        switch status {
        case .pass: .green
        case .tight: .orange
        case .blocked: .red
        }
    }
}

// MARK: - Scroll-Wheel Zoom Catcher

/// Captures scroll-wheel zoom gestures when the pointer is over the 3D viewport without
/// stealing click or drag gestures from SwiftUI.
private struct ScrollWheelZoomCatcher: NSViewRepresentable {
    let onZoom: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onZoom: onZoom)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onZoom = onZoom
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        var onZoom: (CGFloat) -> Void
        private weak var view: NSView?
        private var monitor: Any?

        init(onZoom: @escaping (CGFloat) -> Void) {
            self.onZoom = onZoom
        }

        func attach(to view: NSView) {
            self.view = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self,
                      let view = self.view,
                      let window = view.window,
                      event.window === window else {
                    return event
                }
                let localPoint = view.convert(event.locationInWindow, from: nil)
                guard view.bounds.contains(localPoint), abs(event.scrollingDeltaY) > 0.01 else {
                    return event
                }
                self.onZoom(event.scrollingDeltaY)
                return nil
            }
        }

        func detach() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            view = nil
        }

        isolated deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }
}
