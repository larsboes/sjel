import AppKit
import RoomsKit
import RoomsUI
import SjelKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor enum RoomsCache {
    static var selectedFlat: URL?
    static var catalog: RoomCatalog?
    static var selected: String?
    static let gear = GearModel(SjelPaths.records, read: SjelPaths.gear)
    static var loadState = CachedLoadState()
}

struct RoomsView: View {
    private enum InspectorTab: String, CaseIterable, Identifiable {
        case room = "Furniture"
        case fit = "Fit & Layout"
        case captures = "Captures"
        var id: String { rawValue }
    }

    private enum StageMode: String, CaseIterable, Identifiable {
        case view3D = "3D Model"
        case floorPlan = "2D Floor Plan"
        var id: String { rawValue }
    }

    private enum PlacementSource: String, CaseIterable, Identifiable {
        case vaultItem = "Vault Item"
        case custom = "Custom Size"
        var id: String { rawValue }
    }

    private enum FurnitureFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case unlinked = "Unlinked"
        case linked = "Linked"
        var id: String { rawValue }
    }

    private struct CustomPreset: Identifiable {
        let name: String
        let w: Int
        let d: Int
        let h: Int
        var id: String { name }
    }

    private static let customPresets: [CustomPreset] = [
        CustomPreset(name: "Desk", w: 160, d: 80, h: 75),
        CustomPreset(name: "Sofa", w: 220, d: 95, h: 85),
        CustomPreset(name: "Bed", w: 200, d: 160, h: 55),
        CustomPreset(name: "Shelf", w: 80, d: 40, h: 200),
    ]

    @State private var flats: [RoomCatalog.FlatOption] = []
    @State private var selectedFlat: URL? = RoomsCache.selectedFlat
    @State private var catalog: RoomCatalog? = RoomsCache.catalog
    @State private var selected: String? = RoomsCache.selected
    @State private var picking = false
    @State private var loading = false
    @State private var loadState = RoomsCache.loadState
    @State private var downloadingICloud = false
    @State private var error: String?
    @State private var gear = RoomsCache.gear
    private var items: [GearItem] { gear.items }
    @State private var undoAction: (label: String, perform: () -> Void)?

    // Stage & inspector state
    @State private var stageMode: StageMode = .view3D
    @State private var inspectorPresented = true
    @State private var inspectorTab: InspectorTab = .room
    @State private var highlightedObjectID: String?
    @State private var furnitureFilter: FurnitureFilter = .all
    @State private var selectedRoomGroup: String = "All"

    // Interactive fit & placement state
    @State private var placementEnabled = false
    @State private var placementSource: PlacementSource = .vaultItem
    @State private var testItemID: String?
    @State private var customLabel = "Candidate Piece"
    @State private var customWidthCM = 160
    @State private var customDepthCM = 80
    @State private var customHeightCM = 75
    @State private var placementOffsetX: Double = 0
    @State private var placementOffsetZ: Double = 0
    @State private var placementYawDegrees: Double = 0
    @State private var checkObstacles = true

    // Multi-piece room layout state
    @State private var layoutPieces: [PlacedFurniturePiece] = []
    @State private var savedLayouts: [SavedRoomLayout] = []
    @State private var newLayoutName = ""

    // Photoreal captures and the owner's item models
    @State private var captures = RoomCaptureModel.shared
    @AppStorage("rooms.showOwnItems") private var showOwnItems = true
    @State private var ownItemTurns = OwnItemTurns.read()

    private static let stageWidth: CGFloat = 480
    private static let inspectorWidth: CGFloat = 300

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error {
                HStack(spacing: 8) {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                    Spacer()
                    Button("Dismiss") { self.error = nil }
                        .buttonStyle(.borderless)
                        .font(.callout)
                }
                .padding(.horizontal, SjelSpacing.l)
                .padding(.vertical, SjelSpacing.s)
                .background(.orange.opacity(0.1))
            }

            if let catalog {
                if catalog.scans.isEmpty {
                    ContentUnavailableView(
                        "No Room Scans",
                        systemImage: "cube",
                        description: Text("Save a scan from Sjel on your iPhone, then refresh.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let scan = catalog.scans.first(where: { $0.id == selected }) {
                    workspace(scan, subject: catalog.subject)
                }
            } else if !loading {
                ContentUnavailableView {
                    Label("Review an iPhone Room Scan", systemImage: "cube")
                } description: {
                    Text("Choose a flat’s Scans folder in the vault. Sjel reads the saved scans without changing them.")
                } actions: {
                    Button("Choose Scans Folder…") { picking = true }
                        .buttonStyle(.glassProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: Self.stageWidth, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity, alignment: .topLeading)
        .background {
            // Opening Rooms must not widen the window. The inspector button still opens it on request.
            GeometryReader { geometry in
                Color.clear.onAppear {
                    if geometry.size.width < Self.stageWidth + Self.inspectorWidth { inspectorPresented = false }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let undo = undoAction {
                HStack(spacing: 12) {
                    Text(undo.label)
                        .font(.caption.weight(.medium))
                    Button("Undo") {
                        let action = undo.perform
                        undoAction = nil
                        action()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .keyboardShortcut("z", modifiers: .command)
                    Button {
                        undoAction = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss undo banner")
                }
                .padding(.horizontal, SjelSpacing.l)
                .padding(.vertical, SjelSpacing.s)
                .glassEffect(.regular, in: Capsule())
                .padding(.bottom, SjelSpacing.l)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .toolbar {
            ToolbarItemGroup {
                if !flats.isEmpty {
                    Picker("Flat", selection: $selectedFlat) {
                        ForEach(flats) { flat in
                            Text(flat.name).tag(Optional(flat.scansFolder))
                        }
                    }
                    .accessibilityLabel("Flat")
                    .accessibilityIdentifier("sjel.rooms.flatPicker")
                }
                if let catalog, !catalog.scans.isEmpty {
                    Picker("Scan", selection: $selected) {
                        ForEach(catalog.scans) { scan in
                            Text(scan.isMultiRoom ? "\(scan.title) (Multi)" : scan.title)
                                .tag(Optional(scan.id))
                        }
                    }
                    .accessibilityLabel("Scan")
                    .accessibilityIdentifier("sjel.rooms.scanPicker")
                    .onChange(of: selected) { _, next in
                        RoomsCache.selected = next
                        resetSelectionState()
                    }
                }
                if let note = catalog?.noteURL {
                    Link(destination: note) { Label("Open Flat Note", systemImage: "note.text") }
                }
                Button("Choose Scans Folder…", systemImage: "folder") { picking = true }
                if let catalog {
                    Button("Refresh", systemImage: "arrow.clockwise") { load(catalog.folder) }
                        .keyboardShortcut("r", modifiers: .command)
                        .help(loadState.refreshHelp("Refresh scans"))
                }
            }
        }
        .disabled(loading)
        .task {
            flats = await Self.discoverFlatsAsync()
            guard !Task.isCancelled else { return }
            if let folder = catalog?.folder {
                load(folder)
            } else if let first = flats.first {
                selectedFlat = first.scansFolder
            }
        }
        .onChange(of: selectedFlat) { _, next in
            if let next { load(next) }
        }
        .onChange(of: ItemRebuildModel.shared.storedCount) {
            Task { await gear.load() }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let folder): load(folder)
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .fileDialogDefaultDirectory(SjelPaths.vault.appending(path: "Areas/Housing"))
    }

    // MARK: - Split Workspace

    private func workspace(_ scan: RoomScan, subject: String) -> some View {
        let evaluated = evaluatedLayout(for: scan)
        let previewBox = evaluated.active
        let extraBoxes = evaluated.pinned
        let highlighted = highlightedVolume(for: scan)

        return VStack(spacing: 0) {
            stageHeader(scan, subject: subject)
            Divider()
            stageCanvas(scan, previewBox: previewBox, additionalBoxes: extraBoxes, highlighted: highlighted)
        }
        .frame(minWidth: Self.stageWidth, maxWidth: .infinity, maxHeight: .infinity)
        .inspector(isPresented: $inspectorPresented) {
            VStack(spacing: 0) {
                Picker("Inspector", selection: $inspectorTab) {
                    ForEach(InspectorTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, SjelSpacing.l)
                .padding(.top, SjelSpacing.m)
                .padding(.bottom, SjelSpacing.s)

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if inspectorTab == .room {
                            RefreshApartmentButton {
                                inspectorTab = .captures
                                captures.start(.refresh(flat: subject))
                            }
                            .disabled(captures.running != nil)
                            metricsCard(scan)
                            if let previous = previousScan(before: scan) {
                                scanDiffCard(older: previous, newer: scan)
                            }
                            OwnItemsCard(entries: ownItemEntries(for: scan), isShown: $showOwnItems) { placement in
                                ownItemTurns = OwnItemTurns.rotate(placement.id)
                            }
                            furnitureSection(scan)
                        } else if inspectorTab == .captures {
                            RoomCapturesPanel(model: captures, flat: subject, stamp: scan.stamp) { stamp in
                                if let folder = catalog?.folder { load(folder, showing: stamp) }
                            }
                        } else if let geom = scan.geometry {
                            clearanceInspector(geom, scan: scan, previewBox: previewBox)
                        } else {
                            ContentUnavailableView(
                                "No Floor Geometry",
                                systemImage: "ruler",
                                description: Text("This scan does not include floor geometry for fit testing.")
                            )
                            .padding(.top, SjelSpacing.xl)
                        }
                    }
                    .padding(SjelSpacing.l)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .sjelPageZoom()
            .inspectorColumnWidth(min: Self.inspectorWidth, ideal: 340, max: 400)
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    inspectorPresented.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.right")
                }
                .help(inspectorPresented ? "Hide Room Inspector" : "Show Room Inspector")
            }
        }
        .task(id: scan.id) {
            do {
                savedLayouts = try RoomLayoutStore.load(in: scan.folder)
            } catch {
                savedLayouts = []
                self.error = "The saved layouts of this scan cannot be read. The file is kept: \(error.localizedDescription)"
            }
            await captures.reload()
        }
    }

    private func stageHeader(_ scan: RoomScan, subject: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(subject)
                        .font(.headline)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    if scan.isMultiRoom {
                        SjelStatusPill(text: scan.summary?.rooms.map { "\($0) rooms" } ?? "Multi-room")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                Text("Scan \(scan.title)")
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
                    .foregroundStyle(SjelText.secondary)
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            Picker("View", selection: $stageMode) {
                ForEach(StageMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 184)

            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        if let model = scan.model { openModel(model) }
                    } label: {
                        Label("Preview", systemImage: "cube")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(scan.model == nil)
                    .help("Open USDZ in macOS Preview")

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([scan.folder])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .help("Show scan folder in Finder")
                    .accessibilityLabel("Show scan folder in Finder")
                    .accessibilityIdentifier("sjel.rooms.revealFolder")
                }
            }
        }
        .padding(.horizontal, SjelSpacing.l)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func stageCanvas(
        _ scan: RoomScan,
        previewBox: PlacementPreviewBox?,
        additionalBoxes: [PlacementPreviewBox],
        highlighted: (volume: DetectedObjectVolume, label: String)?
    ) -> some View {
        switch stageMode {
        case .view3D:
            if let model = scan.model {
                Room3DViewer(
                    modelURL: model,
                    placementPreview: previewBox,
                    placementModelURL: activePlacementModelURL(),
                    additionalPlacements: additionalBoxes,
                    highlightedObject: highlighted?.volume,
                    highlightedLabel: highlighted?.label,
                    splat: catalog.flatMap { captures.splat(flat: $0.subject, stamp: scan.stamp) },
                    ownItems: ownPlacements(for: scan),
                    isRoom: true
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("No Local 3D Model", systemImage: "cube.transparent")
                } description: {
                    Text("No local room.usdz or structure.usdz found. If this scan is evicted in iCloud Drive, download it below.")
                } actions: {
                    Button {
                        requestICloudDownload(for: scan)
                    } label: {
                        Label(downloadingICloud ? "Downloading…" : "Download from iCloud", systemImage: "icloud.and.arrow.down")
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(downloadingICloud)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        case .floorPlan:
            if let geom = scan.geometry {
                RoomFloorPlanView(
                    room: geom,
                    objects: scan.objects,
                    placementPreview: previewBox,
                    additionalPlacements: additionalBoxes,
                    highlightedObjectID: highlightedObjectID,
                    placementOffsetX: $placementOffsetX,
                    placementOffsetZ: $placementOffsetZ
                ) { tapped in
                    highlightedObjectID = tapped?.id
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("No Floor Plan Geometry", systemImage: "square.dashed")
                } description: {
                    Text("room.json or structure.json is missing or still in iCloud.")
                } actions: {
                    Button {
                        requestICloudDownload(for: scan)
                    } label: {
                        Label(downloadingICloud ? "Downloading…" : "Download from iCloud", systemImage: "icloud.and.arrow.down")
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(downloadingICloud)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Inspector Cards

    private func metricsCard(_ scan: RoomScan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Scan Summary").font(.subheadline.weight(.semibold))
            if let summary = scan.summary {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    metricChip("Walls", "\(summary.walls)")
                    metricChip("Doors", "\(summary.doors)")
                    metricChip("Windows", "\(summary.windows)")
                    if let objects = scan.objects.isEmpty ? summary.objects : scan.objects.count {
                        metricChip("Objects", "\(objects)")
                    }
                    if let geom = scan.geometry {
                        metricChip("Area", String(format: "~%.1f m²", geom.areaSqM))
                        metricChip("Ceiling", "\(geom.heightCM) cm")
                    }
                }
                if let geom = scan.geometry {
                    Text("Interior span: \(geom.widthCM) × \(geom.depthCM) cm (approximate RoomPlan dimensions).")
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                }
            } else {
                Text("No readable local summary. Download room.json in Finder if it’s only in iCloud, then refresh.")
                    .font(.callout)
                    .foregroundStyle(SjelText.secondary)
            }
        }
        .padding(SjelSpacing.m)
        .sjelCardSurface()
    }

    private func previousScan(before scan: RoomScan) -> RoomScan? {
        guard let scans = catalog?.scans,
              let idx = scans.firstIndex(where: { $0.id == scan.id }),
              idx + 1 < scans.count else { return nil }
        return scans[idx + 1]
    }

    private func scanDiffCard(older: RoomScan, newer: RoomScan) -> some View {
        let diff = RoomScanDiff.compare(
            olderTitle: older.title,
            olderSummary: older.summary.map { ($0.walls, $0.doors, $0.windows, older.geometry?.areaSqM) },
            olderObjects: older.objects,
            newerTitle: newer.title,
            newerSummary: newer.summary.map { ($0.walls, $0.doors, $0.windows, newer.geometry?.areaSqM) },
            newerObjects: newer.objects
        )
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Changes vs \(older.title)", systemImage: "arrow.left.arrow.right")
                    .font(.caption.weight(.semibold))
                Spacer()
                if let area = diff.areaDeltaSqM, abs(area) >= 0.1 {
                    Text(String(format: "%+.1f m²", area))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(SjelText.secondary)
                }
            }
            if diff.isEmpty {
                Text("Same layout and furniture (\(diff.matchedCount) matched).")
                    .font(.caption)
                    .foregroundStyle(SjelText.secondary)
            } else {
                HStack(spacing: 8) {
                    if !diff.addedObjects.isEmpty {
                        Text("+\(diff.addedObjects.count) added")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                    if !diff.removedObjects.isEmpty {
                        Text("-\(diff.removedObjects.count) removed")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    if diff.wallDelta != 0 {
                        Text("\(diff.wallDelta > 0 ? "+" : "")\(diff.wallDelta) walls")
                            .font(.caption)
                            .foregroundStyle(SjelText.secondary)
                    }
                }
                ForEach(diff.addedObjects.prefix(3)) { obj in
                    Text("+ \(obj.category) (\(obj.widthCM)×\(obj.depthCM) cm)")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                ForEach(diff.removedObjects.prefix(3)) { obj in
                    Text("− \(obj.category) (\(obj.widthCM)×\(obj.depthCM) cm)")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(SjelSpacing.m)
        .sjelCardSurface()
    }

    private func metricChip(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.callout.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(.caption)
                .foregroundStyle(SjelText.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, SjelSpacing.s)
        .padding(.vertical, 6)
        .background(SjelSurface.inset, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
    }

    private func clearanceInspector(_ room: RoomGeometry, scan: RoomScan, previewBox: PlacementPreviewBox?) -> some View {
        let measuredItems = items.filter { ($0.widthCM ?? 0) > 0 && ($0.depthCM ?? 0) > 0 }
        let selectedItem = measuredItems.first { $0.id == testItemID } ?? measuredItems.first

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Fit & Placement", systemImage: "ruler")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Toggle("Show in 2D/3D", isOn: $placementEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.callout)
                    .accessibilityLabel("Show fit preview in 2D and 3D")
                    .accessibilityIdentifier("sjel.rooms.fitToggle")
            }

            Picker("Source", selection: $placementSource) {
                ForEach(PlacementSource.allCases) { src in
                    Text(src.rawValue).tag(src)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if placementSource == .vaultItem {
                if measuredItems.isEmpty {
                    Text("No items have a width and depth yet. Switch to Custom Size to test dimensions.")
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                } else {
                    Picker("Vault Item", selection: Binding(
                        get: { selectedItem?.id ?? "" },
                        set: {
                            testItemID = $0
                            placementEnabled = true
                        }
                    )) {
                        ForEach(measuredItems) { item in
                            Text("\(item.name) (\(item.widthCM ?? 0)×\(item.depthCM ?? 0) cm)\(item.modelURL != nil ? " · 3D" : "")")
                                .tag(item.id)
                        }
                    }
                    .labelsHidden()
                }
            } else {
                // Quick presets + custom W × D × H
                HStack(spacing: 4) {
                    ForEach(Self.customPresets) { preset in
                        Button(preset.name) {
                            customLabel = preset.name
                            customWidthCM = preset.w
                            customDepthCM = preset.d
                            customHeightCM = preset.h
                            placementEnabled = true
                        }
                        .buttonStyle(.glass)
                        .controlSize(.mini)
                    }
                }

                HStack(spacing: 6) {
                    dimensionField("W", value: $customWidthCM)
                    dimensionField("D", value: $customDepthCM)
                    dimensionField("H", value: $customHeightCM)
                }
            }

            if placementEnabled, let previewBox {
                let statusColor: Color = switch previewBox.status {
                case .pass: .green
                case .tight: .orange
                case .blocked: .red
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        SjelStatusPill(text: previewBox.status.rawValue.capitalized, tint: statusColor)
                        Text("\(Int(previewBox.yawDegrees.rounded()))°")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(SjelText.secondary)
                        Spacer()
                        Button {
                            placementYawDegrees = (placementYawDegrees + 90).truncatingRemainder(dividingBy: 360)
                        } label: {
                            Label("Rotate 90°", systemImage: "rotate.right")
                                .font(.caption)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.mini)

                        Button {
                            placementOffsetX = 0
                            placementOffsetZ = 0
                            placementYawDegrees = 0
                        } label: {
                            Text("Center")
                                .font(.caption)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.mini)
                    }

                    Text(previewBox.statusReason)
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)

                    let maxX = max(room.bounds.size.width / 2.0, 0.5)
                    let maxZ = max(room.bounds.size.depth / 2.0, 0.5)
                    VStack(spacing: 4) {
                        HStack(spacing: 6) {
                            Text("X")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(SjelText.secondary)
                                .frame(width: 14)
                            Slider(value: $placementOffsetX, in: -maxX...maxX)
                                .controlSize(.mini)
                        }
                        HStack(spacing: 6) {
                            Text("Z")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(SjelText.secondary)
                                .frame(width: 14)
                            Slider(value: $placementOffsetZ, in: -maxZ...maxZ)
                                .controlSize(.mini)
                        }
                    }

                    HStack {
                        Toggle("Check scanned furniture & doors", isOn: $checkObstacles)
                            .font(.caption)
                            .controlSize(.mini)
                        Spacer()
                        Button {
                            pinActivePieceToLayout(previewBox)
                        } label: {
                            Label("Pin to Layout", systemImage: "pin")
                                .font(.caption)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.mini)
                    }
                }
                .padding(SjelSpacing.s)
                .background(SjelSurface.inset, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
            }

            if !layoutPieces.isEmpty || !savedLayouts.isEmpty {
                Divider()
                layoutPlannerControls(scan: scan)
            }
        }
        .padding(SjelSpacing.m)
        .sjelCardSurface()
    }

    private func layoutPlannerControls(scan: RoomScan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Layout Plan (\(layoutPieces.count) pinned)")
                    .font(.caption.weight(.semibold))
                Spacer()
                if !layoutPieces.isEmpty {
                    Button("Clear") { layoutPieces.removeAll() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                }
            }

            ForEach(layoutPieces) { piece in
                HStack(spacing: 6) {
                    Text(piece.label)
                        .font(.caption.weight(.medium))
                    Text("\(piece.widthCM)×\(piece.depthCM) cm · \(Int(piece.yawDegrees))°")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(SjelText.secondary)
                    Spacer()
                    Button {
                        editPinnedPiece(piece)
                    } label: {
                        Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Move this piece")
                    Button(role: .destructive) {
                        layoutPieces.removeAll { $0.id == piece.id }
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(SjelSurface.inset, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
            }

            if !layoutPieces.isEmpty {
                HStack(spacing: 6) {
                    TextField("Layout name (e.g. Desk by window)", text: $newLayoutName)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                    Button("Save") {
                        saveCurrentLayout(in: scan)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(newLayoutName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if !savedLayouts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(savedLayouts) { saved in
                            Button {
                                layoutPieces = saved.pieces
                            } label: {
                                Label("\(saved.name) (\(saved.pieces.count))", systemImage: "square.grid.2x2")
                                    .font(.caption)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.mini)
                        }
                    }
                }
            }
        }
    }

    private func dimensionField(_ label: String, value: Binding<Int>) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(SjelText.secondary)
            TextField(label, value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .font(.caption.monospacedDigit())
                .frame(minWidth: 44)
        }
    }

    // MARK: - Furniture List

    private func furnitureSection(_ scan: RoomScan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Furniture (\(scan.objects.count))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if highlightedObjectID != nil {
                    Button("Clear Highlight") { highlightedObjectID = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }

            if let diagnostic = scan.objectDiagnostic {
                Label(diagnostic, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            } else if scan.objects.isEmpty {
                Text("No furniture detected in this scan.")
                    .font(.callout)
                    .foregroundStyle(SjelText.secondary)
            } else {
                let proposals = catalog.map {
                    RoomLinkMigrator.proposals(flat: $0.subject, newStamp: scan.stamp, newObjects: scan.objects, items: items)
                } ?? []
                if !proposals.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .foregroundStyle(Color.accentColor)
                            Text("\(proposals.count) item\(proposals.count == 1 ? "" : "s") linked to an older scan")
                                .font(.caption.weight(.semibold))
                            Spacer()
                            Button("Carry Over") {
                                carryOverLinks(proposals, to: scan)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                        }
                        ForEach(proposals.prefix(3)) { p in
                            Text("• \(p.item.name) → \(p.targetObject.category) (Δ \(p.differenceCM) cm)")
                                .font(.caption)
                                .foregroundStyle(SjelText.secondary)
                        }
                        if proposals.count > 3 {
                            Text("+\(proposals.count - 3) more")
                                .font(.caption)
                                .foregroundStyle(SjelText.secondary)
                        }
                    }
                    .padding(SjelSpacing.s)
                    .background(SjelSurface.inset, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                }

                Picker("Filter", selection: $furnitureFilter) {
                    ForEach(FurnitureFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                let roomGroups = orderedRoomGroups(for: scan)
                if roomGroups.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        GlassEffectContainer(spacing: 0) {
                            HStack(spacing: SjelSpacing.xs) {
                                ForEach(["All"] + roomGroups, id: \.self) { group in
                                    SjelChip(group, size: .compact, isSelected: selectedRoomGroup == group) {
                                        selectedRoomGroup = group
                                    }
                                }
                            }
                        }
                    }
                }

                let filtered = filteredObjects(for: scan)
                if filtered.isEmpty {
                    Text("No matching items for this filter.")
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                        .padding(.vertical, 6)
                } else if roomGroups.count > 1 && selectedRoomGroup == "All" {
                    let grouped = Dictionary(grouping: filtered) { $0.roomGroupLabel ?? "Other" }
                    let keys = roomGroups.filter { grouped[$0] != nil } + (grouped["Other"] != nil ? ["Other"] : [])
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(keys, id: \.self) { roomName in
                            let objs = grouped[roomName] ?? []
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(roomName) (\(objs.count))")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(SjelText.secondary)
                                ForEach(objs) { object in
                                    objectRow(object, scan: scan)
                                }
                            }
                        }
                    }
                } else {
                    VStack(spacing: 4) {
                        ForEach(filtered) { object in
                            objectRow(object, scan: scan)
                        }
                    }
                }
            }
        }
        .padding(SjelSpacing.m)
        .sjelCardSurface()
    }

    private func orderedRoomGroups(for scan: RoomScan) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for obj in scan.objects {
            if let label = obj.roomGroupLabel, seen.insert(label).inserted {
                result.append(label)
            }
        }
        return result
    }

    private func filteredObjects(for scan: RoomScan) -> [ScanObject] {
        scan.objects.filter { obj in
            if selectedRoomGroup != "All", obj.roomGroupLabel != selectedRoomGroup {
                return false
            }
            let linked = linkedItem(for: obj, scan: scan) != nil
            switch furnitureFilter {
            case .all: return true
            case .linked: return linked
            case .unlinked: return !linked
            }
        }
    }

    private func linkedItem(for object: ScanObject, scan: RoomScan) -> GearItem? {
        guard let flat = catalog?.subject else { return nil }
        let key = "\(flat)/\(scan.stamp)/\(object.id)"
        return items.first { $0.scanObject == key }
    }

    private func objectRow(_ object: ScanObject, scan: RoomScan) -> some View {
        let linked = linkedItem(for: object, scan: scan)
        let isHighlighted = highlightedObjectID == object.id
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(object.category)
                        .font(.callout.weight(.medium))
                    if isHighlighted {
                        Image(systemName: "viewfinder")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Text("\(object.widthCM)×\(object.depthCM)×\(object.heightCM) cm · \(object.confidence)"
                     + (RoomObjectMatcher.fittings.contains(object.category) ? " · fitting" : ""))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(SjelText.secondary)
            }
            Spacer()
            if let linked {
                VStack(alignment: .trailing, spacing: 2) {
                    Label(linked.name, systemImage: "link")
                        .lineLimit(1)
                        .font(.callout)
                    Button("Unlink") { link(linked, to: nil, scan: scan) }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                        .accessibilityLabel("Unlink \(linked.name)")
                }
            } else {
                Menu("Link…") {
                    let matches = RoomObjectMatcher.suggestions(for: object, items: items)
                    if !matches.isEmpty {
                        Section("Closest by size") {
                            ForEach(matches) { match in
                                Button("\(match.item.name)  (Δ \(match.differenceCM) cm)") {
                                    link(match.item, to: object, scan: scan)
                                }
                            }
                        }
                    }
                    Section("All owned items") {
                        ForEach(items.filter { $0.status == "owned" && $0.scanObject == nil }) { item in
                            Button(item.name) { link(item, to: object, scan: scan) }
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .controlSize(.small)
                .accessibilityLabel("Link \(object.category)")
            }
        }
        .padding(.horizontal, SjelSpacing.s)
        .padding(.vertical, 6)
        .background(
            isHighlighted ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.02),
            in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous)
                .strokeBorder(isHighlighted ? Color.accentColor.opacity(0.5) : .clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            highlightedObjectID = isHighlighted ? nil : object.id
        }
    }

    // MARK: - Helpers

    private func ownItemEntries(for scan: RoomScan) -> [OwnItemEntry] {
        guard let flat = catalog?.subject else { return [] }
        return OwnItemEntry.entries(flat: flat, stamp: scan.stamp, objects: scan.objects, items: items,
                                    geometry: scan.geometry, turns: ownItemTurns)
    }

    private func ownPlacements(for scan: RoomScan) -> [OwnItemPlacement] {
        guard showOwnItems else { return [] }
        return ownItemEntries(for: scan).compactMap { entry in
            if case .placed(let placement) = entry.state { placement } else { nil }
        }
    }

    private func evaluatedLayout(for scan: RoomScan) -> (active: PlacementPreviewBox?, pinned: [PlacementPreviewBox]) {
        guard let geom = scan.geometry else { return (nil, []) }
        var pieces = layoutPieces
        let activeID = UUID()
        var hasActive = false
        if let activePiece = buildActivePiece(id: activeID) {
            pieces.append(activePiece)
            hasActive = true
        }
        guard !pieces.isEmpty else { return (nil, []) }
        let evaluated = RoomLayoutEvaluator.evaluate(pieces, in: geom, checkObstacles: checkObstacles)
        if hasActive, let activeEval = evaluated.last {
            return (activeEval.preview, Array(evaluated.dropLast().map(\.preview)))
        }
        return (nil, evaluated.map(\.preview))
    }

    private func buildActivePiece(id: UUID) -> PlacedFurniturePiece? {
        guard placementEnabled else { return nil }
        switch placementSource {
        case .vaultItem:
            let measuredItems = items.filter { ($0.widthCM ?? 0) > 0 && ($0.depthCM ?? 0) > 0 }
            guard let item = measuredItems.first(where: { $0.id == testItemID }) ?? measuredItems.first,
                  let w = item.widthCM, let d = item.depthCM else { return nil }
            return PlacedFurniturePiece(
                id: id,
                label: item.name,
                vaultItemName: item.name,
                widthCM: w,
                depthCM: d,
                heightCM: item.heightCM,
                offsetX: placementOffsetX,
                offsetZ: placementOffsetZ,
                yawDegrees: placementYawDegrees
            )
        case .custom:
            return PlacedFurniturePiece(
                id: id,
                label: customLabel.isEmpty ? "Custom Piece" : customLabel,
                vaultItemName: nil,
                widthCM: max(customWidthCM, 10),
                depthCM: max(customDepthCM, 10),
                heightCM: customHeightCM > 0 ? customHeightCM : nil,
                offsetX: placementOffsetX,
                offsetZ: placementOffsetZ,
                yawDegrees: placementYawDegrees
            )
        }
    }

    private func pinActivePieceToLayout(_ preview: PlacementPreviewBox) {
        guard let piece = buildActivePiece(id: UUID()) else { return }
        layoutPieces.append(piece)
        // Offset the next piece slightly so it doesn't stack identically on top.
        placementOffsetX = min(placementOffsetX + 0.3, 1.5)
    }

    private func editPinnedPiece(_ piece: PlacedFurniturePiece) {
        layoutPieces.removeAll { $0.id == piece.id }
        placementEnabled = true
        placementSource = .custom
        customLabel = piece.label
        customWidthCM = piece.widthCM
        customDepthCM = piece.depthCM
        customHeightCM = piece.heightCM ?? 75
        placementOffsetX = piece.offsetX
        placementOffsetZ = piece.offsetZ
        placementYawDegrees = piece.yawDegrees
    }

    private func saveCurrentLayout(in scan: RoomScan) {
        let name = newLayoutName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !layoutPieces.isEmpty else { return }
        do {
            savedLayouts = try RoomLayoutStore.add(name, pieces: layoutPieces, in: scan.folder)
            newLayoutName = ""
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func activePlacementModelURL() -> URL? {
        guard placementEnabled, placementSource == .vaultItem else { return nil }
        let measuredItems = items.filter { ($0.widthCM ?? 0) > 0 && ($0.depthCM ?? 0) > 0 }
        let item = measuredItems.first(where: { $0.id == testItemID }) ?? measuredItems.first
        return item?.modelURL
    }

    private func carryOverLinks(_ proposals: [LinkCarryOverProposal], to scan: RoomScan) {
        guard let flat = catalog?.subject else { return }
        Task {
            do {
                try await gear.change(proposals.map {
                    RecordChange($0.item.record, values: ItemLink.values(flat: flat, stamp: scan.stamp, object: $0.targetObject))
                })
            } catch { self.error = error.localizedDescription }
        }
    }

    private func highlightedVolume(for scan: RoomScan) -> (volume: DetectedObjectVolume, label: String)? {
        guard let id = highlightedObjectID,
              let obj = scan.objects.first(where: { $0.id == id }),
              let geom = scan.geometry else { return nil }
        return (geom.highlightBox(for: obj), "\(obj.category) (\(obj.widthCM)×\(obj.depthCM) cm)")
    }

    private func resetSelectionState() {
        highlightedObjectID = nil
        selectedRoomGroup = "All"
        placementOffsetX = 0
        placementOffsetZ = 0
        placementYawDegrees = 0
    }

    private func requestICloudDownload(for scan: RoomScan) {
        downloadingICloud = true
        let folder = scan.folder
        let catalogFolder = catalog?.folder
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let candidates = ["structure.usdz", "room.usdz", "captured-room.usdz", "structure.json", "room.json", "objects.json"]
            for name in candidates {
                try? fm.startDownloadingUbiquitousItem(at: folder.appending(path: name))
            }
            if let entries = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                for entry in entries where entry.pathExtension == "icloud" {
                    try? fm.startDownloadingUbiquitousItem(at: entry)
                }
            }
            try? await Task.sleep(for: .seconds(1.5))
            await MainActor.run {
                downloadingICloud = false
                if let catalogFolder { load(catalogFolder) }
            }
        }
    }

    private func link(_ item: GearItem, to object: ScanObject?, scan: RoomScan, recordUndo: Bool = true) {
        guard let flat = catalog?.subject else { return }
        let previousObject = item.scanObject.flatMap { key in
            scan.objects.first { "\(flat)/\(scan.stamp)/\($0.id)" == key }
        }
        Task {
            do {
                try await gear.change(item, ItemLink.values(flat: flat, stamp: scan.stamp, object: object))
                guard recordUndo else { return }
                let label = object.map { "Linked \(item.name) to \($0.category)" } ?? "Unlinked \(item.name)"
                withAnimation(.easeInOut(duration: 0.2)) {
                    undoAction = (label: label, perform: {
                        guard let current = items.first(where: { $0.id == item.id }) else { return }
                        link(current, to: previousObject, scan: scan, recordUndo: false)
                    })
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    @concurrent
    private static func discoverFlatsAsync() async -> [RoomCatalog.FlatOption] {
        RoomCatalog.discoverFlats()
    }

    @concurrent
    private static func readCatalogAsync(_ folder: URL) async throws -> RoomCatalog {
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        return try RoomCatalog.read(folder)
    }

    private func load(_ folder: URL, showing stamp: String? = nil) {
        loading = true
        error = nil
        Task {
            defer { loading = false }
            do {
                let result = try await Self.readCatalogAsync(folder)
                catalog = result
                RoomsCache.catalog = result
                RoomsCache.selectedFlat = folder
                loadState.markLoaded()
                RoomsCache.loadState = loadState
                await gear.load()
                if let stamp, result.scans.contains(where: { $0.id == stamp }) {
                    selected = stamp
                    stageMode = .view3D
                } else if !result.scans.contains(where: { $0.id == selected }) {
                    selected = result.scans.first?.id
                    RoomsCache.selected = selected
                    resetSelectionState()
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func openModel(_ model: URL) {
        guard let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") else {
            error = "Preview isn’t available. Open the model from Finder."
            return
        }
        NSWorkspace.shared.open([model], withApplicationAt: preview, configuration: .init()) { _, failure in
            if failure != nil { Task { @MainActor in error = "Preview couldn’t open this scan. Check the file in Finder." } }
        }
    }
}
