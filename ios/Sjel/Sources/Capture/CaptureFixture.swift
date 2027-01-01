#if DEBUG
import RoomsKit
import SjelKit
import UIKit

/// Invented photos and results for UI tests with `--ui-testing`. The Simulator has no camera, and Vision finds nothing there.
enum CaptureFixture {
    /// Each photo has its own width, and the recognizer knows it by that.
    private enum Scene: Int, CaseIterable {
        case lamp = 601, jacket, letter, shelf, code, blank
    }

    @MainActor static func tray() -> CaptureTray {
        let args = ProcessInfo.processInfo.arguments, files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "sjel-ui-capture", directoryHint: .isDirectory)
        let defaults = UserDefaults(suiteName: "sjel-ui-capture") ?? .standard
        // `--ui-keep-drafts` starts with the tray of the launch before.
        if !args.contains("--ui-keep-drafts") {
            try? files.removeItem(at: root)
            defaults.removePersistentDomain(forName: "sjel-ui-capture")
        }
        return CaptureTray(store: CaptureDraftStore(root: root), recognizer: Recognizer(), defaults: defaults)
    }

    /// Invented records in a stand-in for the web app.
    static func records() -> RecordStore {
        let lamp = SharedRecord(id: "desk-lamp", name: "Desk Lamp", revision: "1", fields: [
            "status": "owned", "category": "home", "packable": "compact", "pack_location": "carry-on", "weight_g": 250,
            "trip_types": ["city"], "width_cm": 24, "depth_cm": 24, "height_cm": 48,
        ])
        // Only the outfit pictures use them. The gear tests count one item.
        let clothes = ProcessInfo.processInfo.arguments.contains("--clothes") ? OutfitSample.clothes() : []
        let pier = SharedRecord(id: "pier", name: "Salt Pier", revision: "1", fields: ["kind": "landmark", "summary": "Along the boardwalk"])
        return RecordStore(server: SampleHomelabServer.address, folder: .temporaryDirectory.appending(path: UUID().uuidString),
                           send: PlanSample.send([.items: [lamp] + clothes, .places: [pier], .tasks: PlanSample.tasks(), .projects: PlanSample.projects(),
                                                  .events: PlanSample.events(), .goals: PlanSample.goals()]))
    }

    @MainActor static func camera() -> CaptureCamera {
        let camera = CaptureCamera()
        camera.samples = Scene.allCases.compactMap { photo($0).jpegData(compressionQuality: 0.9) }
        return camera
    }

    private struct Recognizer: PhotoRecognizing {
        func evidence(in photo: UIImage) async -> PhotoEvidence {
            let one = [CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.6)]
            return switch Scene(rawValue: Int(photo.size.width * photo.scale)) {
            case .lamp: PhotoEvidence(labels: [.init(name: "lamp", isPrecise: true)], objects: one)
            case .jacket: PhotoEvidence(labels: [.init(name: "jacket", isPrecise: true)], text: ["Acme", "Size: L", "Navy"], objects: one)
            case .letter: PhotoEvidence(labels: [.init(name: "document", isPrecise: true)], text: ["Sample Warranty", "Example Shop", "Date 1 January", "Total 12.00", "Thank you"], pageArea: 0.6)
            case .shelf: PhotoEvidence(labels: [.init(name: "bookshelf", isPrecise: true)], objects: shelfItems)
            case .code: PhotoEvidence(barcodes: ["4006381333931"])
            case .blank: PhotoEvidence()
            // A part of the shelf photo.
            case nil: PhotoEvidence(labels: [.init(name: "box", isPrecise: false)], objects: one)
            }
        }

        func suggestion(for evidence: PhotoEvidence, fallback: GearItemAnalyzer.Suggestion) async -> GearItemAnalyzer.Suggestion { fallback }
        func cutout(of photo: UIImage) async -> UIImage? { nil }
    }

    /// The middle of an invented photo, as a stand-in for a piece without its background.
    static func cutout(_ photo: UIImage) -> UIImage? {
        guard let image = photo.cgImage else { return nil }
        let box = CGRect(x: 0, y: 0, width: image.width, height: image.height).insetBy(dx: CGFloat(image.width) * 0.18, dy: CGFloat(image.height) * 0.2)
        return image.cropping(to: box).map { UIImage(cgImage: $0) }
    }

    private static let shelfItems = [CGRect(x: 0.12, y: 0.16, width: 0.3, height: 0.2), CGRect(x: 0.55, y: 0.14, width: 0.32, height: 0.22),
                                     CGRect(x: 0.14, y: 0.56, width: 0.34, height: 0.22), CGRect(x: 0.6, y: 0.58, width: 0.24, height: 0.2)]

    @MainActor private static func photo(_ scene: Scene) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: scene.rawValue, height: 800)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(hue: CGFloat(scene.rawValue - 600) / 7, saturation: 0.18, brightness: 0.82, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            func draw(_ symbol: String, in box: CGRect, _ color: UIColor) {
                let image = UIImage(systemName: symbol)?.withTintColor(color, renderingMode: .alwaysOriginal)
                guard let image else { return }
                let scale = min(box.width / image.size.width, box.height / image.size.height)
                let fitted = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                image.draw(in: CGRect(x: box.midX - fitted.width / 2, y: box.midY - fitted.height / 2, width: fitted.width, height: fitted.height))
            }
            let middle = CGRect(x: 130, y: 200, width: size.width - 260, height: 400)
            switch scene {
            case .lamp: draw("lamp.desk.fill", in: middle, .darkGray)
            case .jacket: draw("jacket.fill", in: middle, .systemIndigo)
            case .code: draw("barcode", in: middle, .black)
            case .blank: break
            case .letter:
                UIColor.white.setFill()
                context.fill(CGRect(x: 90, y: 90, width: size.width - 180, height: 620))
                ("Sample Warranty" as NSString).draw(at: CGPoint(x: 130, y: 140), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 38)])
                UIColor.lightGray.setFill()
                for line in 0..<9 { context.fill(CGRect(x: 130, y: 230 + line * 46, width: line % 3 == 2 ? 200 : 340, height: 14)) }
            case .shelf:
                UIColor.brown.setFill()
                for y in [300, 640] { context.fill(CGRect(x: 40, y: y, width: scene.rawValue - 80, height: 22)) }
                for (box, symbol) in zip(shelfItems, ["books.vertical.fill", "camera.fill", "gamecontroller.fill", "cup.and.saucer.fill"]) {
                    draw(symbol, in: CGRect(x: box.minX * size.width, y: box.minY * size.height, width: box.width * size.width, height: box.height * size.height), .darkGray)
                }
            }
        }
    }
}
#endif
