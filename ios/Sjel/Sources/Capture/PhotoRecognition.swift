import CoreGraphics
import Foundation
import UIKit
import Vision

/// What Vision found in one photo, before any decision.
struct PhotoEvidence: Sendable, Equatable {
    struct Label: Sendable, Equatable {
        let name: String
        /// Vision is right about this label in at least `VisionRecognizer.precision` of its test photos.
        let isPrecise: Bool
    }
    /// Best first.
    var labels: [Label] = []
    /// Lines of text, from the top.
    var text: [String] = []
    var barcodes: [String] = []
    /// The share of the photo that a sheet of paper covers. 0 without one.
    var pageArea = 0.0
    /// Separate objects, as shares of the photo from its top left corner.
    var objects: [CGRect] = []
}

/// The decision about one photo. It is saved with the draft.
struct PhotoRecognition: Codable, Equatable, Sendable {
    /// Nil when nothing was recognized.
    var kind: CaptureKind?
    /// True when the kind and the name both have strong evidence. Everything else waits for the owner.
    var isSure = false
    var barcode = ""
    /// The items of a shelf photo, as shares of the photo.
    var parts: [CGRect] = []

    static let nothing = PhotoRecognition()
}

enum PhotoClassifier {
    /// A page that covers this share of the photo and has `pageLines` lines is a document.
    static let pageArea = 0.3
    static let pageLines = 4
    /// A photo with this many lines is a document even without a visible page edge.
    static let textLines = 14
    static let shelfItems = 3
    static let storageLabels: Set<String> = ["shelf", "bookshelf", "bookcase", "cabinet", "cupboard", "closet"]

    static func decide(_ evidence: PhotoEvidence, suggestion: GearItemAnalyzer.Suggestion) -> PhotoRecognition {
        let labels = evidence.labels.filter { !GearItemAnalyzer.isGeneric($0.name) }
        let barcode = evidence.barcodes.first ?? ""
        let parts = ShelfSplit.items(in: evidence.objects)
        let isPage = evidence.pageArea >= pageArea && evidence.text.count >= pageLines

        if isPage || evidence.text.count >= textLines {
            // A document goes to the document inbox and is sorted later, so its name does not have to be right.
            return PhotoRecognition(kind: .document, isSure: isPage, barcode: "")
        }
        let isFurniture = labels.contains { $0.isPrecise && storageLabels.contains($0.name.lowercased()) }
        if parts.count >= shelfItems || (isFurniture && parts.count > 1) {
            return PhotoRecognition(kind: .shelf, barcode: barcode, parts: parts)
        }
        if !barcode.isEmpty, labels.isEmpty { return PhotoRecognition(kind: .code, barcode: barcode) }
        guard !labels.isEmpty || !evidence.text.isEmpty || !barcode.isEmpty || !parts.isEmpty else { return .nothing }
        let isSure = labels.first?.isPrecise == true && parts.count <= 1 && suggestion.category != "other" && isGrounded(suggestion.name, in: evidence)
        return PhotoRecognition(kind: .item, isSure: isSure, barcode: barcode, parts: parts)
    }

    /// The whole decision: the kind by rules, and a better name from the recognizer only for an item.
    static func recognize(_ evidence: PhotoEvidence, with recognizer: any PhotoRecognizing) async -> (PhotoRecognition, GearItemAnalyzer.Suggestion) {
        let rules = GearItemAnalyzer.fallbackClassify(visionLabels: evidence.labels.map(\.name), ocrText: evidence.text.joined(separator: "\n"))
        let found = decide(evidence, suggestion: rules)
        switch found.kind {
        case .item:
            let suggestion = await recognizer.suggestion(for: evidence, fallback: rules)
            return (decide(evidence, suggestion: suggestion), suggestion)
        case .document: return (found, .init(name: documentTitle(evidence.text)))
        case .shelf: return (found, .init(category: "household"))
        case .code, nil: return (found, .init())
        }
    }

    /// True when every word of the name was seen in the photo. A name from the language model can contain more.
    static func isGrounded(_ name: String, in evidence: PhotoEvidence) -> Bool {
        func split(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let seen = Set((evidence.labels.map(\.name) + evidence.text).flatMap(split))
        let words = split(name)
        return !words.isEmpty && words.allSatisfy(seen.contains)
    }

    /// The first line that reads like a title.
    static func documentTitle(_ text: [String]) -> String {
        let title = text.prefix(6).first { line in
            let letters = line.count(where: \.isLetter)
            return letters >= 5 && line.count <= 60 && letters * 2 > line.count
        }
        return title.map { Vault.sanitizeFilename($0, fallback: "") } ?? ""
    }
}

/// Looks at photos. The tests and the Simulator use invented results, because Vision returns no labels or cutouts there.
protocol PhotoRecognizing: Sendable {
    func evidence(in photo: UIImage) async -> PhotoEvidence
    func suggestion(for evidence: PhotoEvidence, fallback: GearItemAnalyzer.Suggestion) async -> GearItemAnalyzer.Suggestion
    /// The photo without its background, or nil when no object stands out.
    func cutout(of photo: UIImage) async -> UIImage?
    /// Runs vision evidence extraction and returns a lazy cutout closure that reuses any mask already computed.
    func analyze(_ photo: UIImage) async -> (evidence: PhotoEvidence, makeCutout: @Sendable () async -> UIImage?)
}

extension PhotoRecognizing {
    func analyze(_ photo: UIImage) async -> (evidence: PhotoEvidence, makeCutout: @Sendable () async -> UIImage?) {
        let found = await evidence(in: photo)
        return (found, { await self.cutout(of: photo) })
    }
}

/// Transfers a single-use Vision cutout context from `analyze` to its lazy `makeCutout` closure.
private final class UncheckedCutoutBox: @unchecked Sendable {
    let input: CIImage
    let scale: CGFloat
    let observation: VNInstanceMaskObservation
    let handler: VNImageRequestHandler

    init(input: CIImage, scale: CGFloat, observation: VNInstanceMaskObservation, handler: VNImageRequestHandler) {
        self.input = input
        self.scale = scale
        self.observation = observation
        self.handler = handler
    }
}

/// Vision and the on-device language model. Nothing leaves the iPhone.
struct VisionRecognizer: PhotoRecognizing {
    static let precision: Float = 0.9
    /// A label below this is not shown to anyone.
    private static let minimumConfidence: Float = 0.25

    func evidence(in photo: UIImage) async -> PhotoEvidence {
        await analyze(photo).evidence
    }

    func analyze(_ photo: UIImage) async -> (evidence: PhotoEvidence, makeCutout: @Sendable () async -> UIImage?) {
        guard let input = GearItemAnalyzer.uprightInput(photo) else { return (PhotoEvidence(), { nil }) }
        let classify = VNClassifyImageRequest(), text = VNRecognizeTextRequest(), codes = VNDetectBarcodesRequest()
        let page = VNDetectDocumentSegmentationRequest(), objects = VNGenerateForegroundInstanceMaskRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = true
        text.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(ciImage: input)
        // One by one, because one unsupported request would stop the others.
        for request in [classify, text, codes, page, objects] as [VNRequest] { try? handler.perform([request]) }

        var evidence = PhotoEvidence()
        evidence.labels = (classify.results ?? []).filter { $0.confidence >= Self.minimumConfidence }.prefix(10).map {
            PhotoEvidence.Label(name: $0.identifier.replacingOccurrences(of: "_", with: " "), isPrecise: $0.hasMinimumRecall(0.01, forPrecision: Self.precision))
        }
        evidence.text = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        evidence.barcodes = (codes.results ?? []).compactMap(\.payloadStringValue).filter { !$0.isEmpty }
        if let page = page.results?.first, page.confidence > 0.7 { evidence.pageArea = page.boundingBox.width * page.boundingBox.height }
        let maskObservation = objects.results?.first
        if let maskObservation { evidence.objects = Self.boxes(in: maskObservation.instanceMask) }

        let cutoutBox = maskObservation.map {
            UncheckedCutoutBox(input: input, scale: photo.scale, observation: $0, handler: handler)
        }
        let makeCutout: @Sendable () async -> UIImage? = {
            guard let cutoutBox else { return nil }
            return await Task.detached(priority: .utility) {
                GearItemAnalyzer.liftSubject(
                    from: cutoutBox.input,
                    scale: cutoutBox.scale,
                    observation: cutoutBox.observation,
                    handler: cutoutBox.handler
                )
            }.value
        }
        return (evidence, makeCutout)
    }

    func suggestion(for evidence: PhotoEvidence, fallback: GearItemAnalyzer.Suggestion) async -> GearItemAnalyzer.Suggestion {
        await GearItemAnalyzer.suggestion(labels: evidence.labels.map(\.name), ocrText: evidence.text.joined(separator: "\n"), fallback: fallback)
    }

    func cutout(of photo: UIImage) async -> UIImage? { GearItemAnalyzer.liftSubject(from: photo) }

    /// The bounds of each instance. A pixel of the mask holds the number of its instance, and 0 is the background.
    static func boxes(in mask: CVPixelBuffer) -> [CGRect] {
        guard CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8 else { return [] }
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return [] }
        let width = CVPixelBufferGetWidth(mask), height = CVPixelBufferGetHeight(mask), stride = CVPixelBufferGetBytesPerRow(mask)
        var bounds: [UInt8: (minX: Int, minY: Int, maxX: Int, maxY: Int)] = [:]
        for y in 0..<height {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width where row[x] != 0 {
                let old = bounds[row[x]] ?? (x, y, x, y)
                bounds[row[x]] = (min(old.minX, x), old.minY, max(old.maxX, x), y)
            }
        }
        return bounds.sorted { $0.0 < $1.0 }.map { _, box in
            CGRect(x: Double(box.minX) / Double(width), y: Double(box.minY) / Double(height),
                   width: Double(box.maxX - box.minX + 1) / Double(width), height: Double(box.maxY - box.minY + 1) / Double(height))
        }
    }
}
