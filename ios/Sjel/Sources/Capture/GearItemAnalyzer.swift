import CoreImage
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif
import UIKit
import Vision

/// Suggests an item's name, category and other values from what Vision saw in its photo, and cuts the item out of the photo.
/// Runs completely on-device: rules first, then the on-device model when it is available.
enum GearItemAnalyzer {
    /// The categories of an item note, in the order of the pickers.
    static let categories = [
        "clothing", "footwear", "bags", "tech", "accessories", "sports", "household", "tools", "bathroom", "other"
    ]

    struct Suggestion: Sendable, Equatable {
        /// Empty when nothing gave a name.
        var name = ""
        var category = "other"
        var brand = ""
        var size = ""
        var color = ""
        var summary = ""
    }

    #if canImport(FoundationModels)
    @Generable
    struct GeneratedGearMeta {
        @Guide(description: "Short clean product name, 2 to 5 words, e.g. 'Patagonia Fleece Jacket' or 'Sony WH-1000XM5 Headphones'.")
        var name: String
        @Guide(description: "One of: \(GearItemAnalyzer.categories.joined(separator: ", ")).")
        var category: String
        @Guide(description: "Brand name if visible in text, otherwise empty string.")
        var brand: String
        @Guide(description: "Size label if visible (e.g. M, L, EU 43, 32/32), otherwise empty string.")
        var size: String
        @Guide(description: "Primary color in 1 word if clear, otherwise empty string.")
        var color: String
        @Guide(description: "One concise sentence describing the item.")
        var summary: String
    }
    #endif

    /// Deterministic local classifier from Vision labels & OCR text, testable without camera or LLM.
    static func fallbackClassify(visionLabels: [String], ocrText: String) -> Suggestion {
        let lowerLabels = visionLabels.map { $0.lowercased().replacingOccurrences(of: "_", with: " ") }
        let labelText = lowerLabels.joined(separator: " ")

        let category = inferCategory(labels: labelText, text: ocrText.lowercased())
        let size = extractSize(from: ocrText) ?? ""
        let color = extractColor(from: labelText + " " + ocrText.lowercased()) ?? ""
        let brand = extractBrand(from: ocrText) ?? ""

        let bestLabel = lowerLabels
            .first(where: { !isGeneric($0) && $0.count >= 3 })?
            .capitalized

        var nameParts: [String] = []
        if !brand.isEmpty { nameParts.append(brand) }
        if !color.isEmpty, !(bestLabel?.lowercased().contains(color.lowercased()) ?? false) {
            nameParts.append(color)
        }
        // A colour or a shelf mark alone is no name.
        if let bestLabel {
            nameParts.append(bestLabel)
        } else if category != "other" {
            nameParts.append(category.capitalized)
        } else if brand.isEmpty {
            nameParts = []
        }

        let name = Vault.sanitizeFilename(nameParts.joined(separator: " "), fallback: "")
        let summary = nameParts.isEmpty ? "" : "Owned \(nameParts.joined(separator: " ").lowercased())."
        return Suggestion(name: name, category: category, brand: brand, size: size, color: color, summary: summary)
    }

    /// Asks the on-device model for a better name. Without the model, or when it fails, `fallback` stays.
    static func suggestion(labels: [String], ocrText: String, fallback: Suggestion) async -> Suggestion {
        #if canImport(FoundationModels)
        if OnDeviceIntelligence.isAvailable, (!labels.isEmpty || !ocrText.isEmpty) {
            do {
                let session = LanguageModelSession(
                    instructions: "You catalog personal gear, clothing, and household items for an Obsidian inventory. Be concise and factual. Never invent brands or sizes not present in the OCR text."
                )
                let prompt = """
                Vision labels: \(labels.prefix(8).joined(separator: ", "))
                OCR text from item/tag: \(ocrText.prefix(500))
                Suggest clean item metadata.
                """
                let response = try await session.respond(to: prompt, generating: GeneratedGearMeta.self)
                let cat = categories.contains(response.content.category.lowercased())
                    ? response.content.category.lowercased()
                    : fallback.category
                let cleanName = Vault.sanitizeFilename(
                    response.content.name.trimmingCharacters(in: .whitespacesAndNewlines),
                    fallback: fallback.name
                )
                return Suggestion(
                    name: cleanName,
                    category: cat,
                    brand: response.content.brand.trimmingCharacters(in: .whitespacesAndNewlines),
                    size: response.content.size.trimmingCharacters(in: .whitespacesAndNewlines),
                    color: response.content.color.trimmingCharacters(in: .whitespacesAndNewlines),
                    summary: response.content.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? fallback.summary
                        : response.content.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            } catch {
                return fallback
            }
        }
        #endif

        return fallback
    }

    /// Shared CoreImage context reused across all subject cutouts so Metal/GPU state isn't recreated per photo.
    private static let sharedCIContext = CIContext(options: nil)
    /// A studio off-white.
    private static let backdrop = CIColor(red: 0.96, green: 0.96, blue: 0.97)

    /// Lifts the foreground subject onto a clean studio off-white backdrop using an already-computed
    /// Vision instance mask so `VNGenerateForegroundInstanceMaskRequest` runs once per photo.
    nonisolated static func liftSubject(
        from inputCI: CIImage,
        scale: CGFloat,
        observation: VNInstanceMaskObservation,
        handler: VNImageRequestHandler
    ) -> UIImage? {
        guard !observation.allInstances.isEmpty else { return nil }
        do {
            let maskPixelBuffer = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
            let maskCI = CIImage(cvPixelBuffer: maskPixelBuffer)
            let backdrop = CIImage(color: backdrop).cropped(to: inputCI.extent)

            guard let blend = CIFilter(name: "CIBlendWithMask") else { return nil }
            blend.setValue(inputCI, forKey: kCIInputImageKey)
            blend.setValue(backdrop, forKey: kCIInputBackgroundImageKey)
            blend.setValue(maskCI, forKey: kCIInputMaskImageKey)

            guard let output = blend.outputImage else { return nil }
            guard let outCG = sharedCIContext.createCGImage(output, from: inputCI.extent) else { return nil }
            return UIImage(cgImage: outCG, scale: scale, orientation: .up)
        } catch {
            return nil
        }
    }

    /// Lifts the foreground subject onto a clean studio off-white backdrop using Vision's instance mask.
    /// The result is upright: its pixels need no orientation.
    nonisolated static func liftSubject(from image: UIImage) -> UIImage? {
        guard let inputCI = uprightInput(image) else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(ciImage: inputCI, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first else { return nil }
            return liftSubject(from: inputCI, scale: image.scale, observation: observation, handler: handler)
        } catch {
            return nil
        }
    }

    /// The piece alone on the backdrop, cropped to its outline with a small margin. All pieces then have about the same size.
    nonisolated static func productPhoto(from image: UIImage) -> UIImage? {
        guard let input = uprightInput(image) else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest(), handler = VNImageRequestHandler(ciImage: input, options: [:])
        guard (try? handler.perform([request])) != nil, let seen = request.results?.first, !seen.allInstances.isEmpty,
              let buffer = try? seen.generateMaskedImage(ofInstances: seen.allInstances, from: handler, croppedToInstancesExtent: true) else { return nil }
        return onBackdrop(CIImage(cvPixelBuffer: buffer))
    }

    nonisolated static func onBackdrop(_ piece: CIImage) -> UIImage? {
        let margin = max(piece.extent.width, piece.extent.height) * 0.08
        let frame = piece.extent.insetBy(dx: -margin, dy: -margin).integral
        let whole = piece.composited(over: CIImage(color: backdrop).cropped(to: frame))
        return sharedCIContext.createCGImage(whole, from: frame).map { UIImage(cgImage: $0) }
    }

    // MARK: - Vision Helpers

    /// The pixels as the user sees them. A camera stores a portrait photo on its side, and Vision finds few labels in that.
    nonisolated static func uprightInput(_ image: UIImage) -> CIImage? {
        image.cgImage.map { CIImage(cgImage: $0).oriented(CGImagePropertyOrientation(image.imageOrientation)) }
    }

    // MARK: - Heuristic Rules

    private static let genericLabels: Set<String> = [
        "indoor", "outdoor", "object", "material", "textile", "fabric", "structure", "consumer goods", "product"
    ]

    static func isGeneric(_ label: String) -> Bool { genericLabels.contains(label.lowercased().replacingOccurrences(of: "_", with: " ")) }

    /// A label can be a compound such as "sweatshirt". Text must have the whole word, or "that" would be a hat.
    private static func inferCategory(labels: String, text: String) -> String {
        let labelWords = words(labels), textWords = Set(words(text))
        func found(_ keyword: String) -> Bool {
            if !keyword.allSatisfy(\.isLetter) { return labels.contains(keyword) || text.contains(keyword) }
            let forms = [keyword, keyword + "s", keyword + "es"]
            return labelWords.contains { word in forms.contains(where: word.hasSuffix) } || forms.contains(where: textWords.contains)
        }
        let rules: [(String, [String])] = [
            ("footwear", ["shoe", "sneaker", "boot", "sandal", "footwear", "loafer", "trainer"]),
            ("clothing", ["shirt", "jacket", "coat", "sweater", "hoodie", "jeans", "pants", "trouser", "dress", "t-shirt", "jersey", "apparel", "clothing", "outerwear", "knitwear", "shorts", "sock"]),
            ("bags", ["backpack", "bag", "luggage", "suitcase", "tote", "duffel", "briefcase", "pouch"]),
            ("tech", ["laptop", "phone", "headphone", "earbud", "camera", "keyboard", "mouse", "monitor", "charger", "cable", "tablet", "speaker", "electronics", "usb", "macbook", "ipad", "iphone"]),
            ("accessories", ["watch", "glasses", "sunglasses", "belt", "hat", "cap", "beanie", "scarf", "wallet", "ring", "jewelry"]),
            ("sports", ["bicycle", "bike", "helmet", "racket", "dumbbell", "yoga", "ski", "tent", "sleeping bag", "fitness", "climbing", "running"]),
            ("tools", ["drill", "hammer", "wrench", "screwdriver", "pliers", "saw", "multitool", "tool"]),
            ("bathroom", ["toothbrush", "razor", "shampoo", "towel", "dryer", "skincare", "soap"]),
            ("household", ["chair", "table", "lamp", "mug", "kettle", "pan", "pot", "bottle", "pillow", "blanket", "furniture", "kitchen"]),
        ]
        for (category, keywords) in rules {
            if keywords.contains(where: found) {
                return category
            }
        }
        return "other"
    }

    private static func extractSize(from ocrText: String) -> String? {
        let patterns = [
            #"\b(EU|US|UK)\s?\d{2}(\.5)?\b"#,
            #"\bsize[:\s]+(XXS|XS|S|M|L|XL|XXL|\d{2}(/\d{2})?)\b"#,
            #"\b(XXS|XS|XL|XXL)\b"#,
        ]
        for pattern in patterns {
            if let range = ocrText.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                return String(ocrText[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private static func extractColor(from text: String) -> String? {
        let colors = ["black", "white", "navy", "blue", "grey", "gray", "olive", "green", "beige", "brown", "tan", "red", "burgundy", "yellow", "orange"]
        let found = Set(words(text))
        return colors.first(where: found.contains)?.capitalized
    }

    private static func words(_ text: String) -> [String] { text.split { !$0.isLetter && !$0.isNumber }.map(String.init) }

    private static func extractBrand(from ocrText: String) -> String? {
        let lines = ocrText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 && $0.count <= 24 }
        // Prefer short, mostly-alphabetic lines (e.g. neck label or logo).
        for line in lines {
            let letters = line.filter(\.isLetter).count
            let digits = line.filter(\.isNumber).count
            if letters >= 3 && digits == 0 && !line.lowercased().contains("made in") && !line.lowercased().contains("wash") {
                return line
            }
        }
        return nil
    }
}

private extension CGImagePropertyOrientation {
    /// Core Image numbers the orientations differently from UIKit.
    init(_ orientation: UIImage.Orientation) {
        self = switch orientation {
        case .up: .up
        case .upMirrored: .upMirrored
        case .down: .down
        case .downMirrored: .downMirrored
        case .left: .left
        case .leftMirrored: .leftMirrored
        case .right: .right
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
    }
}
