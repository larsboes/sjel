import Foundation
import QuickLook
import RoomPlan
import SjelKit
import SwiftUI

/// Per-flat Rooms hub on iPhone: browse all saved scans, inspect 2D floor plans & QuickLook 3D/AR,
/// run a quick "Will it fit?" check while furniture shopping, or continue/upgrade any past scan.
struct FlatRoomsHubView: View {
    let flat: String
    @Environment(Vault.self) var vault
    @State private var scans: [SavedRoomScan] = []
    @State private var loading = true
    @State private var guidance = WalkGuide.Info()
    @State private var selected = 0

    var body: some View {
        SjelForm(hour: TodayClock.hour) {
            if let message = guidance.message {
                Section { Label(message, systemImage: "arrow.triangle.2.circlepath").font(.subheadline) }
            }
            if let guide = guidance.guide, guide.targets.indices.contains(selected),
               let plan = scans.first(where: { $0.stamp == guide.source })?.floorPlan {
                let target = guide.targets[selected]
                Section {
                    Picker("Suggested view", selection: $selected) {
                        ForEach(guide.targets.indices, id: \.self) { i in
                            Text("\(i + 1) · \(guide.targets[i].label.capitalized)").tag(i)
                        }
                    }
                    PhoneFloorPlanCanvas(plan: plan, target: target)
                        .frame(height: 200)
                        .accessibilityLabel("Stand at the dot. Face the ring at the \(target.label).")
                    WalkDirections(target: target, floor: guide.floor)
                    NavigationLink {
                        GuidedWalkStart(flat: flat, guide: guide, start: selected)
                    } label: {
                        Label("Start Guided Scan", systemImage: "scope")
                    }
                    .disabled(!RoomCaptureSession.isSupported)
                } header: {
                    Text("Missing angles")
                } footer: {
                    Text("Stand near the dot and aim at the ring. Check the floor is clear. Include the floor and four walls. Saving queues a merge and private 3D sync on your Mac.")
                }
            }
            Section {
                NavigationLink {
                    RoomScanView(flat: flat, apartmentWalk: !scans.isEmpty)
                } label: {
                    Label(scans.isEmpty ? "Start New Room Scan" : "Add Apartment Scan", systemImage: "camera.metering.matrix")
                        .font(.subheadline.weight(.semibold))
                }
                if let latest = scans.first {
                    NavigationLink {
                        RoomScanView(flat: flat, resumeFromStamp: latest.stamp)
                    } label: {
                        Label("Continue Latest Scan (\(latest.displayTitle))", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.medium))
                    }
                }
            } header: {
                Text("Capture")
            } footer: {
                if !RoomCaptureSession.isSupported {
                    Text("RoomPlan capture requires an iPhone with LiDAR. You can still view saved floor plans and check fit.")
                } else if !scans.isEmpty {
                    Text("Add a scan with Photos on. Include walls from your previous scan so the Mac can align them. Continue Latest Scan opens the saved rooms for editing.")
                }
            }

            Section("Saved Scans (\(scans.count))") {
                if loading {
                    ProgressView()
                } else if scans.isEmpty {
                    Text("No saved scans yet for \(flat).")
                        .font(.subheadline)
                        .foregroundStyle(SjelText.secondary)
                } else {
                    ForEach(scans) { scan in
                        NavigationLink {
                            SavedRoomDetailView(flat: flat, scan: scan)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: scan.isMultiRoom ? "square.split.2x2" : "cube")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(scan.displayTitle)
                                            .font(.subheadline.weight(.semibold))
                                        if scan.hasWorldMap {
                                            Text("AR Map")
                                                .font(.caption.weight(.semibold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    Text(scan.subtitle)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(SjelText.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }

            Section {
                NavigationLink {
                    CaptureStorageView()
                } label: {
                    Label("Raw Captures on This iPhone", systemImage: "photo.stack")
                        .font(.subheadline.weight(.medium))
                }
            }
        }
        .navigationTitle(flat)
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .refreshable { await reload() }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        guard let root = vault.root else { scans = []; return }
        let flatName = flat
        let result = await Task.detached(priority: .userInitiated) {
            let scans = SavedRoomScan.loadAll(vaultRoot: root, flat: flatName)
            return (scans, WalkGuide.load(root: root, scans: scans))
        }.value
        scans = result.0
        if guidance.guide?.source != result.1.guide?.source { selected = 0 }
        guidance = result.1
    }
}

/// Detail screen for a saved room scan on iPhone: 2D floor plan, QuickLook 3D/AR,
/// "Will it fit?" calculator, and 1-tap "Continue / Upgrade This Scan".
struct SavedRoomDetailView: View {
    let flat: String
    let scan: SavedRoomScan
    @Environment(Vault.self) var vault
    @State private var previewURL: URL?
    @State private var testWidthCM = 160
    @State private var testDepthCM = 80
    @State private var testHeightCM = 75

    private static let presets: [(String, Int, Int, Int)] = [
        ("Desk", 160, 80, 75),
        ("Sofa", 220, 95, 85),
        ("Bed", 200, 160, 55),
        ("Shelf", 80, 40, 200),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let plan = scan.floorPlan {
                    PhoneFloorPlanCanvas(plan: plan)
                        .frame(height: 240)
                        .clipShape(RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous)
                                .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
                        )

                    HStack(spacing: 10) {
                        statPill("Area", String(format: "~%.1f m²", plan.areaSqM))
                        statPill("Span", "\(plan.widthCM)×\(plan.depthCM)")
                        statPill("Ceiling", "\(plan.heightCM) cm")
                    }
                }

                HStack(spacing: 10) {
                    if let modelURL = scan.modelURL {
                        Button {
                            previewURL = modelURL
                        } label: {
                            Label("View 3D / AR", systemImage: "arkit")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.sjelProminent)
                    }

                    NavigationLink {
                        RoomScanView(flat: flat, resumeFromStamp: scan.stamp)
                    } label: {
                        Label("Continue Scan", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }

                if let plan = scan.floorPlan {
                    willItFitCard(plan: plan)
                }
            }
            .padding(16)
        }
        .navigationTitle(scan.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
        .quickLookPreview($previewURL)
    }

    private func statPill(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
            Text(label)
                .font(.caption)
                .foregroundStyle(SjelText.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .sjelCardSurface()
    }

    private func willItFitCard(plan: SavedRoomScan.FloorPlan) -> some View {
        let fit = plan.evaluateFit(widthCM: max(testWidthCM, 10), depthCM: max(testDepthCM, 10), heightCM: testHeightCM > 0 ? testHeightCM : nil)
        let color: Color = switch fit.status {
        case .comfortable: .green
        case .tight: .orange
        case .doesNotFit: .red
        }

        return VStack(alignment: .leading, spacing: 10) {
            Label("Will It Fit?", systemImage: "ruler")
                .font(.headline)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Self.presets, id: \.0) { preset in
                        Button(preset.0) {
                            testWidthCM = preset.1
                            testDepthCM = preset.2
                            testHeightCM = preset.3
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                }
            }

            HStack(spacing: 8) {
                dimField("W (cm)", value: $testWidthCM)
                dimField("D (cm)", value: $testDepthCM)
                dimField("H (cm)", value: $testHeightCM)
            }

            HStack(spacing: 8) {
                Text(fit.status.rawValue)
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(color.opacity(0.18), in: Capsule())
                    .foregroundStyle(color)
                Text(fit.note)
                    .font(.caption)
                    .foregroundStyle(SjelText.secondary)
            }
        }
        .padding(14)
        .sjelCardSurface()
    }

    private func dimField(_ label: String, value: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(SjelText.secondary)
            TextField(label, value: value, format: .number)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .font(.subheadline.monospacedDigit())
        }
    }
}

struct PhoneFloorPlanCanvas: View {
    let plan: SavedRoomScan.FloorPlan
    var target: WalkGuide.Target?

    var body: some View {
        Canvas { context, size in
            let spanX = max(CGFloat(plan.maxX - plan.minX), 0.5)
            let spanZ = max(CGFloat(plan.maxZ - plan.minZ), 0.5)
            let pad: CGFloat = 22
            let scale = min(max(size.width - pad * 2, 20) / spanX, max(size.height - pad * 2, 20) / spanZ)
            let ox = (size.width - spanX * scale) / 2
            let oz = (size.height - spanZ * scale) / 2

            func pt(_ x: Double, _ z: Double) -> CGPoint {
                CGPoint(x: ox + CGFloat(x - plan.minX) * scale, y: oz + CGFloat(z - plan.minZ) * scale)
            }

            for door in plan.doors {
                let c = pt((door.x1 + door.x2) / 2, (door.z1 + door.z2) / 2)
                let r = CGFloat(max(door.lengthM, 0.9)) * scale
                let circle = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                context.stroke(circle, with: .color(.orange.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }

            for obj in plan.objects {
                let c = pt(obj.cx, obj.cz)
                let w = max(CGFloat(obj.w) * scale, 8)
                let d = max(CGFloat(obj.d) * scale, 8)
                let rect = CGRect(x: c.x - w / 2, y: c.y - d / 2, width: w, height: d)
                context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(.secondary.opacity(0.24)))
            }

            for seg in plan.walls {
                var path = Path()
                path.move(to: pt(seg.x1, seg.z1))
                path.addLine(to: pt(seg.x2, seg.z2))
                context.stroke(path, with: .color(.primary.opacity(0.9)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                let cm = Int((seg.lengthM * 100).rounded())
                if cm >= 70 {
                    let mid = CGPoint(x: (pt(seg.x1, seg.z1).x + pt(seg.x2, seg.z2).x) / 2,
                                      y: (pt(seg.x1, seg.z1).y + pt(seg.x2, seg.z2).y) / 2 - 8)
                    context.draw(Text("\(cm)cm").font(.system(size: 8).monospacedDigit()).foregroundStyle(SjelText.secondary), at: mid, anchor: .center)
                }
            }

            for seg in plan.windows {
                var path = Path()
                path.move(to: pt(seg.x1, seg.z1))
                path.addLine(to: pt(seg.x2, seg.z2))
                context.stroke(path, with: .color(.cyan), style: StrokeStyle(lineWidth: 4))
            }

            for seg in plan.doors {
                var path = Path()
                path.move(to: pt(seg.x1, seg.z1))
                path.addLine(to: pt(seg.x2, seg.z2))
                context.stroke(path, with: .color(.orange), style: StrokeStyle(lineWidth: 4))
            }
            if let target {
                let from = pt(Double(target.stand.x), Double(target.stand.z))
                let to = pt(Double(target.aim.x), Double(target.aim.z))
                var line = Path()
                line.move(to: from)
                line.addLine(to: to)
                context.stroke(line, with: .color(.accentColor), style: StrokeStyle(lineWidth: 3, dash: [4, 3]))
                for (point, filled) in [(from, true), (to, false)] {
                    let circle = Path(ellipseIn: CGRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16))
                    context.fill(circle, with: .color(filled ? .accentColor : .white))
                    context.stroke(circle, with: .color(filled ? .white : .accentColor), lineWidth: 3)
                }
            }
        }
        .background(.primary.opacity(0.04))
    }
}

/// Lightweight reader for saved RoomPlan scans inside the iOS Vault (`Areas/Housing/<flat>/Scans/`).
struct SavedRoomScan: Identifiable, Sendable {
    struct Segment: Sendable {
        let x1: Double, z1: Double, x2: Double, z2: Double
        var lengthM: Double { hypot(x2 - x1, z2 - z1) }
    }

    struct ObjectFootprint: Sendable {
        let cx: Double, cz: Double, w: Double, d: Double
    }

    struct FitVerdict: Sendable {
        enum Status: String, Sendable {
            case comfortable = "Fits comfortably"
            case tight = "Tight fit"
            case doesNotFit = "Does not fit"
        }
        let status: Status
        let note: String
    }

    struct FloorPlan: Sendable {
        let minX: Double, maxX: Double, minZ: Double, maxZ: Double
        let widthCM: Int, depthCM: Int, heightCM: Int
        let walls: [Segment]
        let doors: [Segment]
        let windows: [Segment]
        let objects: [ObjectFootprint]

        var areaSqM: Double { Double(widthCM * depthCM) / 10_000.0 }

        func evaluateFit(widthCM itemW: Int, depthCM itemD: Int, heightCM itemH: Int?) -> FitVerdict {
            if let itemH, itemH > heightCM {
                return FitVerdict(status: .doesNotFit, note: "Height \(itemH) cm exceeds ceiling (\(heightCM) cm).")
            }
            let longItem = max(itemW, itemD)
            let shortItem = min(itemW, itemD)
            let remLong = widthCM - longItem
            let remShort = depthCM - shortItem
            if remLong < 0 || remShort < 0 {
                return FitVerdict(status: .doesNotFit, note: "Exceeds room span (\(widthCM) × \(depthCM) cm).")
            }
            let req = doors.isEmpty ? 75 : 90
            if min(remLong, remShort) >= req {
                return FitVerdict(status: .comfortable, note: "Leaves \(remLong) × \(remShort) cm free (≥ \(req) cm).")
            }
            return FitVerdict(status: .tight, note: "Leaves \(remLong) × \(remShort) cm free (target ≥ \(req) cm).")
        }
    }

    let stamp: String
    let folderURL: URL
    let modelURL: URL?
    let isMultiRoom: Bool
    let hasWorldMap: Bool
    let floorPlan: FloorPlan?

    var id: String { stamp }
    var displayTitle: String {
        stamp.count >= 15
            ? "\(stamp.prefix(10)) \(stamp.dropFirst(11).prefix(2)):\(stamp.suffix(2))"
            : stamp
    }
    var subtitle: String {
        if let p = floorPlan {
            return String(format: "~%.1f m² · %d×%d cm · %d walls · %d obj", p.areaSqM, p.widthCM, p.depthCM, p.walls.count, p.objects.count)
        }
        return isMultiRoom ? "Multi-room structure" : "Room scan"
    }

    nonisolated static func loadAll(vaultRoot: URL, flat: String) -> [SavedRoomScan] {
        (try? Vault.withAccess(root: vaultRoot) { root in
            let scansDir = root.appendingPathComponent("Areas/Housing/\(flat)/Scans", isDirectory: true)
            let children = (try? FileManager.default.contentsOfDirectory(
                at: scansDir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            return children
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
                .map { folder in
                    let stamp = folder.lastPathComponent
                    let structureUSDZ = folder.appendingPathComponent("structure.usdz")
                    let roomUSDZ = folder.appendingPathComponent("room.usdz")
                    let modelURL: URL? = FileManager.default.fileExists(atPath: structureUSDZ.path)
                        ? structureUSDZ
                        : (FileManager.default.fileExists(atPath: roomUSDZ.path) ? roomUSDZ : nil)
                    let structureJSON = folder.appendingPathComponent("structure.json")
                    let roomJSON = folder.appendingPathComponent("room.json")
                    let isMulti = FileManager.default.fileExists(atPath: structureUSDZ.path)
                        || FileManager.default.fileExists(atPath: structureJSON.path)
                    let worldMapURL = folder.appendingPathComponent("worldmap.arworldmap")
                    let hasWorldMap = FileManager.default.fileExists(atPath: worldMapURL.path)
                    let plan = parseFloorPlan(from: FileManager.default.fileExists(atPath: structureJSON.path) ? structureJSON : roomJSON)
                    return SavedRoomScan(
                        stamp: stamp,
                        folderURL: folder,
                        modelURL: modelURL,
                        isMultiRoom: isMulti,
                        hasWorldMap: hasWorldMap,
                        floorPlan: plan
                    )
                }
        }) ?? []
    }

    nonisolated private static func parseFloorPlan(from url: URL) -> FloorPlan? {
        struct SurfaceRaw: Decodable { let dimensions: [Double]; let transform: [Double] }
        struct RoomRaw: Decodable {
            let walls: [SurfaceRaw]?
            let doors: [SurfaceRaw]?
            let windows: [SurfaceRaw]?
            let objects: [SurfaceRaw]?
            let rooms: [RoomRaw]?
        }
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONDecoder().decode(RoomRaw.self, from: data) else { return nil }
        let allWalls = (raw.walls ?? []) + (raw.rooms ?? []).flatMap { $0.walls ?? [] }
        let allDoors = (raw.doors ?? []) + (raw.rooms ?? []).flatMap { $0.doors ?? [] }
        let allWindows = (raw.windows ?? []) + (raw.rooms ?? []).flatMap { $0.windows ?? [] }
        let allObjects = (raw.objects ?? []) + (raw.rooms ?? []).flatMap { $0.objects ?? [] }

        func segs(_ list: [SurfaceRaw]) -> [Segment] {
            list.compactMap { s in
                guard s.transform.count == 16, let len = s.dimensions.first, len > 0.02 else { return nil }
                let tx = s.transform[12], tz = s.transform[14]
                let rx = s.transform[0], rz = s.transform[2]
                let half = len / 2
                return Segment(x1: tx - rx * half, z1: tz - rz * half, x2: tx + rx * half, z2: tz + rz * half)
            }
        }

        let walls = segs(allWalls)
        guard !walls.isEmpty else { return nil }
        var minX = Double.infinity, maxX = -Double.infinity
        var minZ = Double.infinity, maxZ = -Double.infinity
        var maxH = 2.4
        for w in walls {
            minX = min(minX, w.x1, w.x2); maxX = max(maxX, w.x1, w.x2)
            minZ = min(minZ, w.z1, w.z2); maxZ = max(maxZ, w.z1, w.z2)
        }
        for s in allWalls where s.dimensions.count > 1 && s.dimensions[1] > 0.5 {
            maxH = max(maxH, s.dimensions[1])
        }
        let wCM = Int(((maxX - minX) * 100).rounded())
        let dCM = Int(((maxZ - minZ) * 100).rounded())
        let hCM = Int((maxH * 100).rounded())
        guard wCM >= 50, dCM >= 50 else { return nil }

        let objs: [ObjectFootprint] = allObjects.compactMap { o in
            guard o.transform.count == 16, o.dimensions.count >= 3 else { return nil }
            return ObjectFootprint(cx: o.transform[12], cz: o.transform[14], w: max(o.dimensions[0], 0.1), d: max(o.dimensions[2], 0.1))
        }
        return FloorPlan(
            minX: minX, maxX: maxX, minZ: minZ, maxZ: maxZ,
            widthCM: max(wCM, dCM), depthCM: min(wCM, dCM), heightCM: hCM,
            walls: walls, doors: segs(allDoors), windows: segs(allWindows), objects: objs
        )
    }
}
