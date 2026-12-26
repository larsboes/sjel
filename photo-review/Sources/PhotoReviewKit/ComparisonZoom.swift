import SwiftUI

struct ComparisonZoom: Equatable {
    var detail = false {
        didSet {
            if !detail { pan = .zero; face = false; native = false }
        }
    }
    var face = false {
        didSet {
            if face { detail = true; native = false; scale = 3; pan = .zero }
        }
    }
    var native = false
    var scale: CGFloat = 2.5
    // Fractions of the rendered image, so different pane sizes track the same point.
    var pan: CGSize = .zero

    mutating func actualPixels() {
        detail = true
        face = false
        native = true
        pan = .zero
    }

    func size(pixels: CGSize, in box: CGSize, displayScale: CGFloat) -> CGSize {
        guard pixels.width > 0, pixels.height > 0, displayScale > 0 else { return .zero }
        let fit = min(box.width / pixels.width, box.height / pixels.height)
        let factor = native ? 1 / displayScale : fit * (detail ? scale : 1)
        return CGSize(width: pixels.width * factor, height: pixels.height * factor)
    }

    func pinched(_ magnification: CGFloat, pixels: CGSize, in box: CGSize, displayScale: CGFloat) -> Self {
        let fit = Self().size(pixels: pixels, in: box, displayScale: displayScale)
        guard fit.width > 0 else { return self }
        let current = size(pixels: pixels, in: box, displayScale: displayScale)
        var result = self
        result.native = false
        let factor = current.width / fit.width * magnification
        result.detail = factor > 1
        if result.detail { result.scale = min(32, factor) }
        return result
    }

    func dragged(_ translation: CGSize, image: CGSize) -> CGSize {
        CGSize(width: pan.width + translation.width / max(1, image.width),
               height: pan.height + translation.height / max(1, image.height))
    }

    func origin(image: CGSize, in box: CGSize, displayScale: CGFloat, faceRect: CGRect?) -> CGPoint {
        func axis(_ length: CGFloat, _ space: CGFloat, _ offset: CGFloat) -> CGFloat {
            let center = (space - length) / 2
            let position = length <= space ? center : min(0, max(2 * center, center + offset * length))
            return (position * displayScale).rounded() / displayScale
        }
        let rect = face ? faceRect : nil
        // Vision uses a bottom-left origin.
        return CGPoint(x: axis(image.width, box.width, pan.width + 0.5 - (rect?.midX ?? 0.5)),
                       y: axis(image.height, box.height, pan.height + (rect?.midY ?? 0.5) - 0.5))
    }
}

struct ComparisonZoomControls: View {
    @Binding var zoom: ComparisonZoom
    let hasFaces: Bool

    var body: some View {
        if zoom.detail {
            Menu(zoom.native ? "100%" : "\(Double(zoom.scale).formatted(.number.precision(.fractionLength(0...2))))×") {
                ForEach([2.0, 2.5, 4.0], id: \.self) { factor in
                    Button("\(factor.formatted())×") {
                        zoom.native = false
                        zoom.scale = factor
                    }
                }
            }.fixedSize()
            Button("Reset Pan") { zoom.pan = .zero }
                .disabled(zoom.pan == .zero)
        }
        Button("100%") { zoom.actualPixels() }
            .help("Show one image pixel per screen pixel.")
        Toggle("Detail Zoom", systemImage: "plus.magnifyingglass", isOn: $zoom.detail)
            .toggleStyle(.button)
            .keyboardShortcut("z", modifiers: [])
            .help("Toggle detail zoom and synchronized panning (Z).")
        if hasFaces {
            Toggle("Face Zoom", systemImage: "face.dashed", isOn: $zoom.face)
                .toggleStyle(.button)
                .help("Zoom straight to each shot's detected face (F).")
        }
    }
}
