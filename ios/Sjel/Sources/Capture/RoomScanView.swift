import ARKit
import AVFoundation
import RoomPlan
import RoomsKit
import SjelKit
import SwiftUI

struct RoomScanNotice: View {
    let status: String
    let tip: String?

    var body: some View {
        VStack(spacing: 4) {
            Text(status)
                .font(.subheadline)
            if let tip {
                Text(tip)
                    .font(.caption)
                    .foregroundStyle(SjelText.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(12)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
    }
}

/// RoomPlan scan of one room (fast default) or an optional multi-room structure using
/// `StructureBuilder`. Single-room saves `room.usdz`, `room.json` and `objects.json`;
/// multi-room (2+ rooms) builds a `CapturedStructure` and saves `structure.usdz`,
/// `structure.json`, `room.json` and a merged `objects.json` to
/// `Areas/Housing/<flat>/Scans/<stamp>/` and links the folder from the flat note.
/// `RoomFrameRecorder` keeps photos of the same walk on the iPhone, outside the vault.
struct RoomScanView: View {
    private enum Phase {
        case scanning
        case reviewing
        case saving
        case done
    }

    private struct LiveScanMetrics: Equatable {
        var walls = 0
        var doors = 0
        var windows = 0
        var objects = 0

        var hasAny: Bool { walls > 0 || doors > 0 || windows > 0 || objects > 0 }
    }

    private struct RoomDimensions {
        let widthCM: Int
        let depthCM: Int
        let heightCM: Int
        var areaSqM: Double { Double(widthCM * depthCM) / 10_000.0 }
        var label: String {
            String(format: "%.1f m² · %d×%d×%d cm", areaSqM, widthCM, depthCM, heightCM)
        }
    }

    static let roomLabelPresets = [
        "Living Room", "Bedroom", "Kitchen", "Hallway", "Office", "Bathroom", "Dining Room", "Balcony"
    ]

    private struct LabeledCapturedRoom: Identifiable {
        let id = UUID()
        var label: String
        let room: CapturedRoom
        /// The `captureSessionID` that scanned the room, which also names its photos. Nil for a room from an earlier scan.
        var segment: Int?

        var dimensions: RoomDimensions? {
            RoomScanView.estimateDimensions(for: room)
        }

        var summary: String {
            var parts = ["\(room.walls.count)w · \(room.doors.count)d · \(room.objects.count) obj"]
            if let dim = dimensions {
                parts.append(dim.label)
            }
            return parts.joined(separator: " • ")
        }
    }

    private struct PendingExport {
        /// The name of the scan folder in the vault. Nil until the save makes the folder, and kept for a retry.
        var stamp: String?
        let tmp: URL
        let files: [(String, URL)]
        /// What the line in the note of the flat says about the scan.
        let description: String
        let summaryMessage: String
        var roomFromCapture = RoomCaptureManifest.identity
        /// See `RoomCaptureManifest.alignment_error_m`.
        var alignmentError: Double? = 0
        /// False when no single transform puts the photos of every room on the saved model.
        var photosFitModel = true
    }

    let flat: String
    /// Optional scan folder stamp (e.g. `2026-12-11_2200`) to resume & upgrade on another day.
    var resumeFromStamp: String? = nil
    /// A separate walk for the Mac to align. Loading the previous rooms would discard the current photos.
    var apartmentWalk = false
    var walk: GuidedWalk?
    @Environment(Vault.self) var vault
    @Environment(\.dismiss) private var dismiss

    @State private var phase: Phase = .scanning
    @State private var captureSessionID = 0
    @State private var stopRequested = false
    @State private var finalizingRoom = false
    @State private var status = "Move slowly around the room. Point at walls, doors, windows and furniture."
    @State private var saveFailed = false
    @State private var structureMergeFailed = false
    @State private var capturedRooms: [LabeledCapturedRoom] = []
    @State private var pendingExport: PendingExport?
    /// True while files are copied into the vault. Leaving the screen then does not stop the save.
    @State private var isStoring = false
    @State private var hasLeft = false
    @State private var saveTask: Task<Void, Never>?
    @State private var liveMetrics = LiveScanMetrics()
    @State private var torchOn = false
    @State private var activeLabelEditID: UUID?
    @State private var previousScanRooms: [LabeledCapturedRoom] = []
    @State private var previousScanStamp: String?
    @State private var arSession = ARSession()
    @State private var initialWorldMap: ARWorldMap?
    @State private var capturedWorldMapData: Data?
    @State private var recorder = RoomFrameRecorder()
    @AppStorage("roomScanRecordsPhotos") private var recordsPhotos = true

    /// The saved map, only when rooms of that scan are part of this one. A fresh scan keeps one coordinate system
    /// for all its rooms. Loading the map for its second room would move the origin.
    private var worldMapForScan: ARWorldMap? {
        walk?.map ?? (capturedRooms.contains { $0.segment == nil } ? initialWorldMap : nil)
    }

    private var newRooms: [LabeledCapturedRoom] { Self.scannedNow(capturedRooms, segment: \.segment) }

    /// The rooms of this session, without the ones loaded from an earlier scan.
    nonisolated static func scannedNow<Room>(_ rooms: [Room], segment: (Room) -> Int?) -> [Room] {
        rooms.filter { segment($0) != nil }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            RoomCaptureRepresentable(
                arSession: arSession,
                initialWorldMap: worldMapForScan,
                stopRequested: $stopRequested,
                onUpdate: handleLiveUpdate,
                onInstruction: handleCoachingInstruction,
                onRoom: { [segment = captureSessionID] in handleCapturedRoom($0, segment: segment) },
                onError: handleCaptureError
            )
            .id(captureSessionID)
            .ignoresSafeArea()

            VStack(spacing: 12) {
                if phase == .scanning {
                    HStack(spacing: 8) {
                        if !capturedRooms.isEmpty {
                            Text("Room \(capturedRooms.count + 1) • \(capturedRooms.count) saved")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .glassEffect(.regular, in: Capsule())
                        }
                        if liveMetrics.hasAny {
                            Text("\(liveMetrics.walls)w · \(liveMetrics.doors)d · \(liveMetrics.windows)win · \(liveMetrics.objects) obj")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .glassEffect(.regular, in: Capsule())
                        }
                        Spacer()
                        if Self.hasTorch {
                            Button {
                                toggleTorch()
                            } label: {
                                Image(systemName: torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                                    .font(.callout)
                                    .padding(8)
                                    .glassEffect(
                                        torchOn ? .regular.tint(.yellow.opacity(0.35)).interactive() : .regular.interactive(),
                                        in: Circle()
                                    )
                            }
                            .accessibilityLabel(torchOn ? "Turn off flashlight" : "Turn on flashlight")
                        }
                    }
                    .padding(.top, 8)

                    HStack {
                        photoToggle
                        Spacer()
                    }
                    if let walk, recordsPhotos, recorder.notice == nil, !recorder.isFull {
                        VStack(spacing: 6) {
                            WalkDirections(target: walk.current, floor: walk.guide.floor)
                            Text(walk.instruction).font(.subheadline.monospacedDigit())
                            HStack {
                                Label("\(walk.finished.count) of \(walk.guide.targets.count) angles",
                                      systemImage: walk.finished.contains(walk.index) ? "checkmark.circle.fill" : "scope")
                                Spacer()
                                Button(walk.finished.contains(walk.index) ? "Next angle" : "Skip") {
                                    walk.index = (walk.index + 1) % walk.guide.targets.count
                                }
                                .buttonStyle(.glass)
                            }
                            .font(.caption.weight(.medium))
                        }
                        .padding(12)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))
                    }
                }

                Spacer()

                GlassEffectContainer(spacing: 12) {
                    VStack(spacing: 12) {
                        RoomScanNotice(status: status, tip: scanTip)

                        controls
                    }
                }
            }
            .padding()
        }
        .navigationTitle(flat)
        .navigationBarTitleDisplayMode(.inline)
        // Another tab would end the scan: `onDisappear` deletes the photos of every room.
        .toolbarVisibility(.hidden, for: .tabBar)
        .holdsNavigation()
        .task {
            recorder.isEnabled = recordsPhotos
            recorder.walk = walk
            recorder.start(arSession, segment: captureSessionID, loadsWorldMap: walk != nil)
            if !apartmentWalk { loadPreviousScanRooms() }
        }
        .onChange(of: recordsPhotos) { recorder.isEnabled = recordsPhotos }
        .onDisappear {
            hasLeft = true
            setTorch(false)
            if !isStoring { discardScan() }
        }
    }

    private var scanTip: String? {
        guard phase == .scanning, !finalizingRoom, !recorder.isFull, recorder.notice == nil else { return nil }
        guard recordsPhotos else { return apartmentWalk ? "Turn on Photos to update the apartment’s 3D view." : nil }
        return recorder.hint?.rawValue
    }

    private var photoToggle: some View {
        let text = if !recordsPhotos {
            "Photos off"
        } else if let notice = recorder.notice {
            notice
        } else {
            recorder.isFull ? "\(recorder.photoCount) photos · full" : "\(recorder.photoCount) photos"
        }
        return Button {
            recordsPhotos.toggle()
        } label: {
            Label(text, systemImage: recordsPhotos ? "camera.fill" : "camera")
                .font(.caption.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .glassEffect(
                    recordsPhotos ? .regular.tint(.accentColor.opacity(0.35)).interactive() : .regular.interactive(),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Record photos")
        .accessibilityValue(text)
        .accessibilityAddTraits(recordsPhotos ? [.isToggle, .isSelected] : .isToggle)
    }

    @ViewBuilder
    private var controls: some View {
        switch phase {
        case .done:
            Button("Close") { dismiss() }
                .buttonStyle(.sjelProminent)

        case .scanning:
            VStack(spacing: 10) {
                if capturedRooms.isEmpty, !previousScanRooms.isEmpty, let stamp = previousScanStamp {
                    Button {
                        loadPreviousIntoSession()
                    } label: {
                        Label(
                            "Upgrade Scan \(String(stamp.prefix(10))) (\(previousScanRooms.count) room\(previousScanRooms.count == 1 ? "" : "s"))",
                            systemImage: "arrow.triangle.2.circlepath"
                        )
                        .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                    .disabled(finalizingRoom)
                }

                HStack(spacing: 12) {
                    if !capturedRooms.isEmpty {
                        Button("Back to Rooms", role: .cancel) {
                            cancelCurrentRoomScan()
                        }
                        .buttonStyle(.glass)
                        .disabled(finalizingRoom)
                    }
                    Button(finalizingRoom ? "Finishing…" : "Done") {
                        finalizingRoom = true
                        status = "Building the room model…"
                        recorder.stop()
                        stopRequested = true
                    }
                    .buttonStyle(.sjelProminent)
                    .disabled(finalizingRoom || (walk != nil && recorder.photoCount == 0))
                }
            }

        case .reviewing:
            VStack(spacing: 10) {
                roomListCard

                if saveFailed {
                    VStack(spacing: 8) {
                        if structureMergeFailed, !newRooms.isEmpty, capturedRooms.count > newRooms.count {
                            Button("Save New Room Only") {
                                saveNewRoomsOnly()
                            }
                            .buttonStyle(.sjelProminent)
                        }
                        HStack(spacing: 12) {
                            Button("Close", role: .cancel) {
                                cleanupPendingExport()
                                dismiss()
                            }
                            .buttonStyle(.glass)
                            Button("Retry Save") {
                                startSave()
                            }
                            .buttonStyle(.sjelProminent)
                        }
                    }
                } else {
                    HStack(spacing: 10) {
                        Button("Retake", role: .destructive) {
                            if let last = capturedRooms.last {
                                removeRoom(id: last.id)
                            }
                        }
                        .buttonStyle(.glass)

                        if walk == nil {
                            Button("+ Room") {
                                startAnotherRoom()
                            }
                            .buttonStyle(.glass)
                        }

                        Button(capturedRooms.count > 1 ? "Save (\(capturedRooms.count))" : "Save Room") {
                            startSave()
                        }
                        .buttonStyle(.sjelProminent)
                    }
                }
            }

        case .saving:
            ProgressView()
                .padding(.vertical, 4)
        }
    }

    private var roomListCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Compact 2D footprint preview of the latest captured room so bad walls are caught before saving.
            if let latest = capturedRooms.last {
                MiniRoomFootprintPreview(room: latest.room)
                    .frame(height: 110)
                    .clipShape(RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous)
                            .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
                    )
            }

            ForEach($capturedRooms) { $entry in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField("Room name", text: $entry.label)
                            .textFieldStyle(.roundedBorder)
                            .font(.subheadline)
                        Button {
                            activeLabelEditID = (activeLabelEditID == entry.id) ? nil : entry.id
                        } label: {
                            Image(systemName: "tag")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Quick labels for \(entry.label)")
                        if capturedRooms.count > 1 {
                            Button(role: .destructive) {
                                removeRoom(id: entry.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(entry.label)")
                        }
                    }

                    Text(entry.summary)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(SjelText.secondary)

                    if activeLabelEditID == entry.id || capturedRooms.count == 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(Self.roomLabelPresets, id: \.self) { preset in
                                    Button(preset) {
                                        entry.label = preset
                                        activeLabelEditID = nil
                                    }
                                    .font(.caption2.weight(entry.label == preset ? .semibold : .regular))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        entry.label == preset ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.08),
                                        in: Capsule()
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
    }

    private func handleLiveUpdate(walls: Int, doors: Int, windows: Int, objects: Int) {
        liveMetrics = LiveScanMetrics(walls: walls, doors: doors, windows: windows, objects: objects)
    }

    private func handleCoachingInstruction(_ message: String) {
        guard phase == .scanning, !finalizingRoom else { return }
        status = message
    }

    private static var hasTorch: Bool {
        AVCaptureDevice.default(for: .video)?.hasTorch == true
    }

    private func toggleTorch() {
        setTorch(!torchOn)
    }

    private func setTorch(_ enabled: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else {
            torchOn = false
            return
        }
        do {
            try device.lockForConfiguration()
            device.torchMode = enabled ? .on : .off
            device.unlockForConfiguration()
            torchOn = enabled
        } catch {
            torchOn = false
        }
    }

    nonisolated private static func estimateDimensions(for room: CapturedRoom) -> RoomDimensions? {
        var minX = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var maxY = -Float.greatestFiniteMagnitude
        var minZ = Float.greatestFiniteMagnitude
        var maxZ = -Float.greatestFiniteMagnitude
        var found = false

        for wall in room.walls {
            let t = wall.transform
            let tx = t.columns.3.x, ty = t.columns.3.y, tz = t.columns.3.z
            let rx = t.columns.0.x, ry = t.columns.0.y, rz = t.columns.0.z
            let ux = t.columns.1.x, uy = t.columns.1.y, uz = t.columns.1.z
            let halfLen = wall.dimensions.x / 2
            let halfH = max(wall.dimensions.y, 2.0) / 2
            for sx: Float in [-1, 1] {
                for sy: Float in [-1, 1] {
                    let px = tx + rx * halfLen * sx + ux * halfH * sy
                    let py = ty + ry * halfLen * sx + uy * halfH * sy
                    let pz = tz + rz * halfLen * sx + uz * halfH * sy
                    guard px.isFinite, py.isFinite, pz.isFinite else { continue }
                    minX = min(minX, px); maxX = max(maxX, px)
                    minY = min(minY, py); maxY = max(maxY, py)
                    minZ = min(minZ, pz); maxZ = max(maxZ, pz)
                    found = true
                }
            }
        }
        guard found else { return nil }
        let w = Int(((maxX - minX) * 100).rounded())
        let d = Int(((maxZ - minZ) * 100).rounded())
        let h = Int((max(maxY - minY, 0.5) * 100).rounded())
        guard w >= 50, d >= 50 else { return nil }
        return RoomDimensions(widthCM: max(w, d), depthCM: min(w, d), heightCM: h)
    }

    private func handleCapturedRoom(_ room: CapturedRoom, segment: Int) {
        setTorch(false)
        liveMetrics = LiveScanMetrics()
        finalizingRoom = false
        cleanupPendingExport()
        saveFailed = false
        structureMergeFailed = false
        let label = nextRoomLabel(for: room)
        recorder.stop()
        capturedRooms.append(LabeledCapturedRoom(label: label, room: room, segment: segment))
        captureCurrentWorldMap()
        phase = .reviewing
        if capturedRooms.count == 1 {
            status = "Room captured. Save now, or scan another room to build a multi-room structure."
        } else {
            status = "\(capturedRooms.count) rooms ready. Save as a combined structure, or scan another room."
        }
    }

    private func captureCurrentWorldMap() {
        let session = arSession
        Task {
            if let map = try? await session.currentWorldMap(),
               let data = try? NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true) {
                capturedWorldMapData = data
            }
        }
    }

    private func saveNewRoomsOnly() {
        guard !newRooms.isEmpty else { return }
        capturedRooms = newRooms
        structureMergeFailed = false
        cleanupPendingExport()
        startSave()
    }

    private func handleCaptureError(_ message: String) {
        recorder.stop()
        finalizingRoom = false
        status = message
        if !capturedRooms.isEmpty {
            phase = .reviewing
        }
    }

    private func startAnotherRoom() {
        cleanupPendingExport()
        saveFailed = false
        finalizingRoom = false
        stopRequested = false
        captureSessionID += 1
        recorder.start(arSession, segment: captureSessionID, loadsWorldMap: worldMapForScan != nil)
        phase = .scanning
        status = "Move into room \(capturedRooms.count + 1) and scan its walls, doors, windows and furniture."
    }

    private func cancelCurrentRoomScan() {
        // RoomPlan can still deliver this room. The save drops the photos of every attempt that is not in the list.
        recorder.stop()
        stopRequested = true
        finalizingRoom = false
        phase = .reviewing
        status = "\(capturedRooms.count) room\(capturedRooms.count == 1 ? "" : "s") ready to save."
    }

    private func removeRoom(id: UUID) {
        cleanupPendingExport()
        // Its photos go too: a retake replaces a bad attempt, and a removed room may be private.
        if let segment = capturedRooms.first(where: { $0.id == id })?.segment { recorder.discard(segment: segment) }
        capturedRooms.removeAll { $0.id == id }
        if capturedRooms.isEmpty {
            startAnotherRoom()
        } else {
            status = "\(capturedRooms.count) room\(capturedRooms.count == 1 ? "" : "s") ready to save."
        }
    }

    private func nextRoomLabel(for room: CapturedRoom) -> String {
        let base = Self.defaultLabel(for: room, index: capturedRooms.count + 1)
        let existing = Set(capturedRooms.map { $0.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        if !existing.contains(base.lowercased()) {
            return base
        }
        var n = 2
        while existing.contains("\(base) \(n)".lowercased()) {
            n += 1
        }
        return "\(base) \(n)"
    }

    nonisolated private static func defaultLabel(for room: CapturedRoom, index: Int) -> String {
        if let section = room.sections.first(where: { $0.label != .unidentified }) {
            switch section.label {
            case .livingRoom: return "Living Room"
            case .bedroom: return "Bedroom"
            case .bathroom: return "Bathroom"
            case .kitchen: return "Kitchen"
            case .diningRoom: return "Dining Room"
            case .unidentified: break
            @unknown default: break
            }
        }
        return "Room \(index)"
    }

    private func startSave() {
        guard !capturedRooms.isEmpty else { return }
        phase = .saving
        saveFailed = false
        let roomsSnapshot = capturedRooms
        let isMultiRoom = roomsSnapshot.count > 1
        status = pendingExport != nil
            ? "Retrying save…"
            : (isMultiRoom ? "Building multi-room structure…" : "Saving room to vault…")

        saveTask?.cancel()
        saveTask = Task { @MainActor in
            await performSave(rooms: roomsSnapshot)
        }
    }

    private func performSave(rooms: [LabeledCapturedRoom]) async {
        do {
            let export: PendingExport
            if let existing = pendingExport {
                export = existing
            } else if rooms.count == 1, let single = rooms.first {
                export = try buildSingleRoomExport(single)
                pendingExport = export
            } else {
                export = try await buildMultiRoomExport(rooms)
                pendingExport = export
            }

            try Task.checkCancellation()
            let scans = "Areas/Housing/\(flat)/Scans", files = try vault.files
            isStoring = true
            defer { isStoring = false }
            let stamp: String
            if let known = export.stamp {
                stamp = known
            } else {
                stamp = try await Task.detached { try files.makeScanFolder(in: scans) }.value
                pendingExport?.stamp = stamp
            }
            let folder = "\(scans)/\(stamp)", stored = export.files
            try await Task.detached { try files.store(stored, in: folder) }.value
            try vault.appendScanLine("- `Scans/\(stamp)/`: \(export.description)", toNote: "Areas/Housing/\(flat)/\(flat).md")
            cleanupPendingExport()
            capturedRooms = []
            let saved = "Saved to \(folder): \(export.summaryMessage)."
            status = saved
            saveFailed = false
            // The scan is safe in the vault. Nothing below can fail it.
            let outcome = await recorder.finish(
                segments: Set(rooms.compactMap(\.segment)), flat: flat, stamp: stamp,
                roomFromCapture: export.roomFromCapture, alignmentError: export.alignmentError
            )
            if let walk, case .saved(let count) = outcome {
                let guide = walk.guide
                do {
                    try await Task.detached {
                        try guide.request(files: files, folder: folder, photos: count)
                    }.value
                    status = "\(count) photos saved. Connect and unlock this iPhone near your Mac. It will check alignment, merge and sync automatically."
                } catch {
                    status = saved + " Could not queue the merge." + Self.photoSummary(outcome, fitModel: export.photosFitModel)
                }
            } else {
                status = saved + Self.photoSummary(outcome, fitModel: export.photosFitModel)
            }
            phase = .done
        } catch is CancellationError {
            return
        } catch let buildError as StructureBuilder.BuildError where buildError == .invalidRoomLocation {
            status = "Rooms couldn't be aligned automatically (tip: start scanning from a shared doorway, or save the new room separately)."
            structureMergeFailed = true
            saveFailed = true
            phase = .reviewing
        } catch {
            status = "Could not save: \(error.localizedDescription)"
            saveFailed = true
            phase = .reviewing
        }
        saveTask = nil
        if hasLeft { discardScan() }
    }

    /// Ends everything that the screen started.
    private func discardScan() {
        recorder.cancel()
        saveTask?.cancel()
        saveTask = nil
        cleanupPendingExport()
    }

    static func photoSummary(_ outcome: RoomFrameRecorder.Outcome, fitModel: Bool) -> String {
        switch outcome {
        case .nothingRecorded: " No photos recorded."
        case .failed: " The photos could not be kept."
        case .saved(let count):
            " \(count) \(count == 1 ? "photo" : "photos") saved on this iPhone."
                + (fitModel ? "" : " They may not line up with every room of the model.")
                + "\n\nConnect and unlock this iPhone. On your Mac, open Rooms and choose Refresh Apartment."
        }
    }

    private func buildSingleRoomExport(_ entry: LabeledCapturedRoom) throws -> PendingExport {
        let room = entry.room
        let label = RoomScanObjectMerger.normalizeRoomLabel(entry.label, fallbackIndex: 1)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("room-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let usdz = tmp.appendingPathComponent("room.usdz")
        try room.export(to: usdz, exportOptions: .parametric)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        let json = tmp.appendingPathComponent("room.json")
        try encoder.encode(room).write(to: json)

        let objects = tmp.appendingPathComponent("objects.json")
        try encoder.encode(ScanObjects(room)).write(to: objects)

        let labels = tmp.appendingPathComponent(RoomLabels.fileName)
        try encoder.encode(RoomLabels([(room.identifier, label)])).write(to: labels)

        var files: [(String, URL)] = [("room.usdz", usdz), ("room.json", json), ("objects.json", objects), (RoomLabels.fileName, labels)]
        if let mapData = capturedWorldMapData {
            let mapURL = tmp.appendingPathComponent("worldmap.arworldmap")
            if (try? mapData.write(to: mapURL)) != nil {
                files.append(("worldmap.arworldmap", mapURL))
            }
        }

        let counts = "\(room.walls.count) walls, \(room.doors.count) doors, \(room.windows.count) windows, \(room.objects.count) objects"
        return PendingExport(
            tmp: tmp,
            files: files,
            description: "RoomPlan scan of \(label) (\(counts)).",
            summaryMessage: counts
        )
    }

    private func buildMultiRoomExport(_ entries: [LabeledCapturedRoom]) async throws -> PendingExport {
        let inputRooms = entries.map(\.room)
        let structure = try await Self.buildStructure(from: inputRooms)
        try Task.checkCancellation()
        let photographed = entries.filter { $0.segment.map { recorder.hasPhotos(segment: $0) } ?? false }.map(\.room)
        let alignment = RoomAlignment.solve(rooms: photographed, structure: structure)
        if !photographed.isEmpty { RoomFrameRecorder.logAlignment(alignment) }

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("room-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let structureUSDZ = tmp.appendingPathComponent("structure.usdz")
        try structure.export(to: structureUSDZ, exportOptions: .parametric)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let structureData = try encoder.encode(structure)

        let structureJSON = tmp.appendingPathComponent("structure.json")
        try structureData.write(to: structureJSON)

        let roomJSON = tmp.appendingPathComponent("room.json")
        try structureData.write(to: roomJSON)

        let labelsByID = Dictionary(uniqueKeysWithValues: entries.enumerated().map { index, entry in
            (entry.room.identifier, RoomScanObjectMerger.normalizeRoomLabel(entry.label, fallbackIndex: index + 1))
        })
        let labeledRooms: [(label: String, room: CapturedRoom)]
        if !structure.rooms.isEmpty {
            labeledRooms = structure.rooms.enumerated().map { index, room in
                let fallbackLabel = index < entries.count
                    ? RoomScanObjectMerger.normalizeRoomLabel(entries[index].label, fallbackIndex: index + 1)
                    : "Room \(index + 1)"
                return (labelsByID[room.identifier] ?? fallbackLabel, room)
            }
        } else {
            labeledRooms = entries.enumerated().map { index, entry in
                (RoomScanObjectMerger.normalizeRoomLabel(entry.label, fallbackIndex: index + 1), entry.room)
            }
        }

        let mergedObjects = try ScanObjects(labeledRooms: labeledRooms)
        let objectsURL = tmp.appendingPathComponent("objects.json")
        try encoder.encode(mergedObjects).write(to: objectsURL)

        let labelsURL = tmp.appendingPathComponent(RoomLabels.fileName)
        try encoder.encode(RoomLabels(labeledRooms.map { ($0.room.identifier, $0.label) })).write(to: labelsURL)

        var files: [(String, URL)] = [
            (RoomLabels.fileName, labelsURL),
            ("structure.usdz", structureUSDZ),
            ("structure.json", structureJSON),
            ("room.json", roomJSON),
            ("objects.json", objectsURL),
        ]
        if let mapData = capturedWorldMapData {
            let mapURL = tmp.appendingPathComponent("worldmap.arworldmap")
            if (try? mapData.write(to: mapURL)) != nil {
                files.append(("worldmap.arworldmap", mapURL))
            }
        }

        let roomNames = labeledRooms.map(\.label).joined(separator: ", ")
        let counts = "\(structure.walls.count) walls, \(structure.doors.count) doors, \(structure.windows.count) windows, \(mergedObjects.objects.count) objects"
        return PendingExport(
            tmp: tmp,
            files: files,
            description: "RoomPlan multi-room structure (\(labeledRooms.count) rooms: \(roomNames); \(counts)).",
            summaryMessage: "\(labeledRooms.count) rooms (\(counts))",
            roomFromCapture: alignment?.columnMajor ?? RoomCaptureManifest.identity,
            alignmentError: alignment?.worstElementOffset,
            photosFitModel: alignment?.fitsAllRooms ?? false
        )
    }

    private nonisolated static func buildStructure(from rooms: [CapturedRoom]) async throws -> CapturedStructure {
        let builder = StructureBuilder(options: [.beautifyObjects])
        return try await builder.capturedStructure(from: rooms)
    }

    private func cleanupPendingExport() {
        if let tmp = pendingExport?.tmp {
            try? FileManager.default.removeItem(at: tmp)
        }
        pendingExport = nil
    }

    /// Loads the latest saved scan for this flat so the user can add or replace a single room
    /// without rescanning the entire apartment.
    private func loadPreviousScanRooms() {
        guard let root = vault.root else { return }
        let flatName = flat
        let targetStamp = resumeFromStamp
        Task.detached(priority: .utility) {
            let loaded: (stamp: String, rooms: [(String, CapturedRoom)], worldMapData: Data?)? = try? Vault.withAccess(root: root) { vaultRoot in
                let scansDir = vaultRoot.appendingPathComponent("Areas/Housing/\(flatName)/Scans", isDirectory: true)
                let children = (try? FileManager.default.contentsOfDirectory(
                    at: scansDir,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
                let folders = children
                    .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                    .sorted { $0.lastPathComponent > $1.lastPathComponent }

                let orderedFolders: [URL]
                if let targetStamp, let match = folders.first(where: { $0.lastPathComponent == targetStamp }) {
                    orderedFolders = [match]
                } else {
                    orderedFolders = folders
                }

                let decoder = JSONDecoder()
                for folder in orderedFolders {
                    let mapURL = folder.appendingPathComponent("worldmap.arworldmap")
                    let mapData = try? Data(contentsOf: mapURL)
                    let labels = (try? Data(contentsOf: folder.appendingPathComponent(RoomLabels.fileName)))
                        .flatMap { try? decoder.decode(RoomLabels.self, from: $0) }

                    let structureURL = folder.appendingPathComponent("structure.json")
                    if let data = try? Data(contentsOf: structureURL),
                       let structure = try? decoder.decode(CapturedStructure.self, from: data),
                       !structure.rooms.isEmpty {
                        let pairs = structure.rooms.enumerated().map { idx, room in
                            (labels?[room.identifier] ?? Self.defaultLabel(for: room, index: idx + 1), room)
                        }
                        return (folder.lastPathComponent, pairs, mapData)
                    }
                    let roomURL = folder.appendingPathComponent("room.json")
                    if let data = try? Data(contentsOf: roomURL),
                       let room = try? decoder.decode(CapturedRoom.self, from: data) {
                        return (folder.lastPathComponent, [(labels?[room.identifier] ?? Self.defaultLabel(for: room, index: 1), room)], mapData)
                    }
                }
                return nil
            }
            guard let loaded else { return }
            let worldMap: ARWorldMap? = loaded.worldMapData.flatMap {
                try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: $0)
            }
            await MainActor.run {
                previousScanStamp = loaded.stamp
                previousScanRooms = loaded.rooms.map { LabeledCapturedRoom(label: $0.0, room: $0.1) }
                if let worldMap {
                    initialWorldMap = worldMap
                }
                if targetStamp != nil && capturedRooms.isEmpty {
                    loadPreviousIntoSession()
                }
            }
        }
    }

    private func loadPreviousIntoSession() {
        guard !previousScanRooms.isEmpty else { return }
        setTorch(false)
        // The saved map brings its own coordinate system, so photos from before it do not fit.
        recorder.discard(segment: captureSessionID)
        stopRequested = true
        finalizingRoom = false
        capturedRooms = previousScanRooms
        phase = .reviewing
        let mapNote = initialWorldMap != nil
            ? " ARWorldMap loaded—point at a previously scanned doorway to align."
            : " Start the next room from a shared doorway so RoomPlan can align it."
        status = "Loaded \(capturedRooms.count) room\(capturedRooms.count == 1 ? "" : "s").\(mapNote)"
    }
}

/// The room names of a scan, by RoomPlan identifier. RoomPlan's own files have no place for them.
/// A scan saved before this file existed gets suggested names.
struct RoomLabels: Codable, Equatable {
    static let fileName = "labels.json"
    private var labels: [String: String]

    init(_ rooms: [(id: UUID, label: String)]) {
        labels = Dictionary(rooms.map { ($0.id.uuidString, $0.label) }, uniquingKeysWith: { first, _ in first })
    }

    subscript(id: UUID) -> String? { labels[id.uuidString] }
}

/// Hardware-independent representation of a detected room object used for unit-testable
/// single-room and multi-room `objects.json` normalization.
struct RawScanObject: Sendable, Equatable {
    let category: String
    let confidence: String
    let dimensions_m: [Double]
    let source_id: String?
}

struct LabeledRoomObjects: Sendable, Equatable {
    let label: String
    let objects: [RawScanObject]
}

/// Pure-Swift merger and unique-ID normalizer producing `ScanObjects` compatible with
/// `mac/Sjel/Sources/Rooms/ScanObjects.swift`.
enum RoomScanObjectMerger {
    static func normalizeRoomLabel(_ raw: String, fallbackIndex: Int) -> String {
        let collapsed = raw
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? "Room \(fallbackIndex)" : collapsed
    }

    static func roomIDPrefix(for label: String, fallbackIndex: Int) -> String {
        let normalized = normalizeRoomLabel(label, fallbackIndex: fallbackIndex)
        let tokens = normalized
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return "Room\(fallbackIndex)" }
        return tokens.map { token in
            token.prefix(1).uppercased() + token.dropFirst()
        }.joined()
    }

    static func normalizeCategory(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Object" }
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }

    static func normalizeConfidence(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "high": "high"
        case "medium": "medium"
        default: "low"
        }
    }

    private static func confidenceRank(_ confidence: String) -> Int {
        switch confidence {
        case "high": 3
        case "medium": 2
        default: 1
        }
    }

    /// Merges one or more labeled rooms into a validated `ScanObjects` contract.
    /// - Single-room scans preserve `<Category><Index>` IDs (e.g. `Chair0`).
    /// - Multi-room scans prefix IDs with a unique room slug (e.g. `Kitchen-Table0`)
    ///   while keeping `category` pure for Mac furniture matching and deduplicating
    ///   any shared `source_id` by keeping the higher-confidence detection.
    static func merge(_ rooms: [LabeledRoomObjects]) throws -> ScanObjects {
        let multiRoom = rooms.count > 1

        var usedPrefixes = Set<String>()
        let roomPrefixes: [String] = rooms.enumerated().map { index, room in
            let base = roomIDPrefix(for: room.label, fallbackIndex: index + 1)
            guard multiRoom else { return base }
            var candidate = base
            var suffix = 2
            while !usedPrefixes.insert(candidate).inserted {
                candidate = "\(base)\(suffix)"
                suffix += 1
            }
            return candidate
        }

        var merged: [ScanObject] = []
        var usedIDs = Set<String>()
        var sourceIndex: [String: Int] = [:]

        for (roomIdx, room) in rooms.enumerated() {
            let prefix = roomPrefixes[roomIdx]
            var categoryCounts: [String: Int] = [:]

            for raw in room.objects {
                let category = normalizeCategory(raw.category)
                let confidence = normalizeConfidence(raw.confidence)
                let cleanSource: String? = raw.source_id.flatMap { value in
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                }

                if let cleanSource, let existingIdx = sourceIndex[cleanSource] {
                    let existing = merged[existingIdx]
                    if confidenceRank(confidence) > confidenceRank(existing.confidence) {
                        merged[existingIdx] = ScanObject(
                            id: existing.id,
                            category: category,
                            confidence: confidence,
                            dimensions_m: raw.dimensions_m,
                            source_id: cleanSource
                        )
                    }
                    continue
                }

                var index = categoryCounts[category, default: 0]
                var candidateID = multiRoom ? "\(prefix)-\(category)\(index)" : "\(category)\(index)"
                while !usedIDs.insert(candidateID).inserted {
                    index += 1
                    candidateID = multiRoom ? "\(prefix)-\(category)\(index)" : "\(category)\(index)"
                }
                categoryCounts[category] = index + 1

                if let cleanSource {
                    sourceIndex[cleanSource] = merged.count
                }
                merged.append(ScanObject(
                    id: candidateID,
                    category: category,
                    confidence: confidence,
                    dimensions_m: raw.dimensions_m,
                    source_id: cleanSource
                ))
            }
        }

        return try ScanObjects(objects: merged)
    }
}

/// The detected furniture in a fixed format that Sjel for Mac reads to link items.
/// RoomPlan encodes `CapturedRoom` with its own coder, whose keys the SDK does not document.
/// The fields follow the objects in the Sjel `roomplan-capture/v1` draft, so the Mac reads
/// old and new scans with one decoder. `dimensions_m` is RoomPlan's x (width), y (height),
/// z (depth) in metres.
extension ScanObjects {
    init(_ room: CapturedRoom) throws {
        let merged = try RoomScanObjectMerger.merge([
            LabeledRoomObjects(label: "Room 1", objects: Self.rawObjects(from: room))
        ])
        try self.init(objects: merged.objects)
    }

    init(labeledRooms: [(label: String, room: CapturedRoom)]) throws {
        let inputs = labeledRooms.map { entry in
            LabeledRoomObjects(label: entry.label, objects: Self.rawObjects(from: entry.room))
        }
        let merged = try RoomScanObjectMerger.merge(inputs)
        try self.init(objects: merged.objects)
    }

    private static func rawObjects(from room: CapturedRoom) -> [RawScanObject] {
        room.objects.map { object in
            let confidence: String = switch object.confidence {
            case .high: "high"
            case .medium: "medium"
            default: "low"
            }
            return RawScanObject(
                category: String(describing: object.category),
                confidence: confidence,
                dimensions_m: [object.dimensions.x, object.dimensions.y, object.dimensions.z].map(Double.init),
                source_id: object.identifier.uuidString
            )
        }
    }
}

private struct MiniRoomFootprintPreview: View {
    let room: CapturedRoom

    var body: some View {
        Canvas { context, size in
            let segments = wallSegments(from: room.walls)
            guard !segments.isEmpty else { return }

            var minX = Float.greatestFiniteMagnitude
            var maxX = -Float.greatestFiniteMagnitude
            var minZ = Float.greatestFiniteMagnitude
            var maxZ = -Float.greatestFiniteMagnitude
            for seg in segments {
                minX = min(minX, seg.x1, seg.x2)
                maxX = max(maxX, seg.x1, seg.x2)
                minZ = min(minZ, seg.z1, seg.z2)
                maxZ = max(maxZ, seg.z1, seg.z2)
            }

            let spanX = max(CGFloat(maxX - minX), 0.5)
            let spanZ = max(CGFloat(maxZ - minZ), 0.5)
            let pad: CGFloat = 14
            let scale = min(max(size.width - pad * 2, 20) / spanX, max(size.height - pad * 2, 20) / spanZ)
            let ox = (size.width - spanX * scale) / 2
            let oz = (size.height - spanZ * scale) / 2

            func pt(_ x: Float, _ z: Float) -> CGPoint {
                CGPoint(x: ox + CGFloat(x - minX) * scale, y: oz + CGFloat(z - minZ) * scale)
            }

            // Furniture footprints
            for obj in room.objects {
                let c = pt(obj.transform.columns.3.x, obj.transform.columns.3.z)
                let w = max(CGFloat(obj.dimensions.x) * scale, 6)
                let d = max(CGFloat(obj.dimensions.z) * scale, 6)
                let rect = CGRect(x: c.x - w / 2, y: c.y - d / 2, width: w, height: d)
                context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(.secondary.opacity(0.28)))
            }

            // Walls
            for seg in segments {
                var path = Path()
                path.move(to: pt(seg.x1, seg.z1))
                path.addLine(to: pt(seg.x2, seg.z2))
                context.stroke(path, with: .color(.primary.opacity(0.9)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }

            // Windows (cyan) & Doors (orange)
            for seg in wallSegments(from: room.windows) {
                var path = Path()
                path.move(to: pt(seg.x1, seg.z1))
                path.addLine(to: pt(seg.x2, seg.z2))
                context.stroke(path, with: .color(.cyan), style: StrokeStyle(lineWidth: 3.5))
            }
            for seg in wallSegments(from: room.doors) {
                var path = Path()
                path.move(to: pt(seg.x1, seg.z1))
                path.addLine(to: pt(seg.x2, seg.z2))
                context.stroke(path, with: .color(.orange), style: StrokeStyle(lineWidth: 3.5))
            }
        }
        .background(.primary.opacity(0.05))
    }

    private func wallSegments(from surfaces: [CapturedRoom.Surface]) -> [(x1: Float, z1: Float, x2: Float, z2: Float)] {
        surfaces.compactMap { s in
            let half = s.dimensions.x / 2
            guard half > 0.01 else { return nil }
            let tx = s.transform.columns.3.x
            let tz = s.transform.columns.3.z
            let rx = s.transform.columns.0.x
            let rz = s.transform.columns.0.z
            let x1 = tx - rx * half, z1 = tz - rz * half
            let x2 = tx + rx * half, z2 = tz + rz * half
            guard x1.isFinite, z1.isFinite, x2.isFinite, z2.isFinite else { return nil }
            return (x1, z1, x2, z2)
        }
    }
}

private struct RoomCaptureRepresentable: UIViewRepresentable {
    let arSession: ARSession
    let initialWorldMap: ARWorldMap?
    @Binding var stopRequested: Bool
    let onUpdate: @MainActor @Sendable (Int, Int, Int, Int) -> Void
    let onInstruction: @MainActor @Sendable (String) -> Void
    let onRoom: (CapturedRoom) -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> RoomCaptureCoordinator {
        RoomCaptureCoordinator(onUpdate: onUpdate, onInstruction: onInstruction, onRoom: onRoom, onError: onError)
    }

    func makeUIView(context: Context) -> RoomCaptureView {
        if let initialWorldMap, ARWorldTrackingConfiguration.isSupported {
            let arConfig = ARWorldTrackingConfiguration()
            arConfig.initialWorldMap = initialWorldMap
            arSession.run(arConfig)
        }
        let view = RoomCaptureView(frame: .zero, arSession: arSession)
        view.delegate = context.coordinator
        view.captureSession.delegate = context.coordinator
        context.coordinator.previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        view.captureSession.run(configuration: RoomCaptureSession.Configuration())
        UIApplication.shared.isIdleTimerDisabled = true
        return view
    }

    func updateUIView(_ view: RoomCaptureView, context: Context) {
        if stopRequested && !context.coordinator.stopped {
            context.coordinator.stopped = true
            view.captureSession.stop(pauseARSession: false)
        }
    }

    static func dismantleUIView(_ view: RoomCaptureView, coordinator: RoomCaptureCoordinator) {
        if !coordinator.stopped { view.captureSession.stop(pauseARSession: false) }
        UIApplication.shared.isIdleTimerDisabled = coordinator.previousIdleTimerDisabled
    }
}

@objc(ScanRoomCaptureCoordinator)
final class RoomCaptureCoordinator: NSObject, RoomCaptureViewDelegate, RoomCaptureSessionDelegate, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    var stopped = false
    var previousIdleTimerDisabled = false
    let onUpdate: @MainActor @Sendable (Int, Int, Int, Int) -> Void
    let onInstruction: @MainActor @Sendable (String) -> Void
    let onRoom: (CapturedRoom) -> Void
    let onError: (String) -> Void

    init(
        onUpdate: @escaping @MainActor @Sendable (Int, Int, Int, Int) -> Void,
        onInstruction: @escaping @MainActor @Sendable (String) -> Void,
        onRoom: @escaping (CapturedRoom) -> Void,
        onError: @escaping (String) -> Void
    ) {
        self.onUpdate = onUpdate
        self.onInstruction = onInstruction
        self.onRoom = onRoom
        self.onError = onError
    }
    required init?(coder: NSCoder) { nil }
    func encode(with coder: NSCoder) {}

    nonisolated func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        let walls = room.walls.count
        let doors = room.doors.count
        let windows = room.windows.count
        let objects = room.objects.count
        let callback = onUpdate
        Task { @MainActor in
            callback(walls, doors, windows, objects)
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        let message: String? = switch instruction {
        case .moveCloseToWall: "Move a bit closer to the wall."
        case .moveAwayFromWall: "Step slightly back from the wall."
        case .slowDown: "Move more slowly for cleaner geometry."
        case .turnOnLight: "More light helps—tap the flashlight icon above."
        case .lowTexture: "Point at edges, corners, or furniture for tracking."
        case .normal: "Scanning smoothly. Cover all corners, doors, and furniture."
        @unknown default: nil
        }
        guard let message else { return }
        let callback = onInstruction
        Task { @MainActor in
            callback(message)
        }
    }

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        if let error { onError("Scan ended: \(error.localizedDescription)"); return false }
        return true
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        if let error { onError("Could not build the room: \(error.localizedDescription)"); return }
        onRoom(processedResult)
    }
}
