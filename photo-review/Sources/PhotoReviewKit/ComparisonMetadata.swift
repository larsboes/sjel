import ImageIO
import SjelKit
import SwiftUI

struct ComparisonMetadata: Sendable {
    enum Field: String, CaseIterable {
        case exposure = "Exposure", lens = "Lens", pixels = "Pixels", file = "File"
    }

    var seconds: Double?
    var aperture: Double?
    var iso: Int?
    var lens: String?
    var focalLength: Double?
    var width: Int?
    var height: Int?
    var bytes: Int64?

    init(width: Int? = nil, height: Int? = nil, bytes: Int64? = nil, source: CGImageSource? = nil) {
        let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        func positive<T: BinaryInteger>(_ value: T?) -> T? {
            guard let value, value > 0 else { return nil }
            return value
        }
        func number(_ key: CFString) -> Double? {
            guard let value = exif?[key] as? Double, value.isFinite, value > 0 else { return nil }
            return value
        }
        seconds = number(kCGImagePropertyExifExposureTime)
        aperture = number(kCGImagePropertyExifFNumber)
        iso = positive((exif?[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first)
        lens = (exif?[kCGImagePropertyExifLensModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if lens?.isEmpty == true { lens = nil }
        focalLength = number(kCGImagePropertyExifFocalLength)
        self.width = positive(width) ?? positive(properties?[kCGImagePropertyPixelWidth] as? Int)
        self.height = positive(height) ?? positive(properties?[kCGImagePropertyPixelHeight] as? Int)
        self.bytes = positive(bytes)
    }

    func value(_ field: Field) -> String? {
        switch field {
        case .exposure:
            let shutter = seconds.map { $0 < 0.5 ? "1/\((1 / $0).formatted(.number.precision(.fractionLength(0...2)))) s" : "\($0.formatted()) s" }
            let values = [shutter, aperture.map { "ƒ/\($0.formatted())" }, iso.map { "ISO \($0)" }].compactMap { $0 }
            return values.isEmpty ? nil : values.joined(separator: " · ")
        case .lens:
            let values = [lens, focalLength.map { "\($0.formatted()) mm" }].compactMap { $0 }
            return values.isEmpty ? nil : values.joined(separator: " · ")
        case .pixels:
            guard let width, let height else { return nil }
            return "\(width)×\(height)"
        case .file:
            return bytes.map { "\($0.formatted()) B" }
        }
    }

    func differs(_ field: Field, from other: Self?) -> Bool {
        guard let other else { return false }
        switch field {
        case .exposure: return seconds != other.seconds || aperture != other.aperture || iso != other.iso
        case .lens: return lens != other.lens || focalLength != other.focalLength
        case .pixels: return value(field) != other.value(field)
        case .file: return bytes != other.bytes
        }
    }
}

struct ComparisonMetadataView: View {
    let metadata: ComparisonMetadata?
    let other: ComparisonMetadata?

    var body: some View {
        Grid(alignment: .leading, verticalSpacing: 2) {
            ForEach(ComparisonMetadata.Field.allCases, id: \.self) { field in
                let differs = metadata?.differs(field, from: other) == true
                let text = metadata?.value(field) ?? (metadata == nil ? "Loading…" : "Missing")
                GridRow {
                    Text(field.rawValue).foregroundStyle(SjelText.secondary)
                    Text(differs ? "≠ \(text)" : text)
                        .fontWeight(differs ? .bold : .regular)
                        .lineLimit(1)
                        .help(text)
                        .accessibilityLabel(differs ? "Different: \(text)" : text)
                }
            }
        }
        .font(.caption.monospacedDigit())
    }
}
