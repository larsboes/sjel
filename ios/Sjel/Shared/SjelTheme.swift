import SwiftUI

extension Color {
    /// Sjel's deep blue-black, for surfaces that stay dark in every appearance (the mood widget).
    static let sjelNight = Color(uiColor: .sjelNight)
}

private extension UIColor {
    static let sjelNight = UIColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1)
}

/// Wrapping horizontal flow layout for tags, emotions, and filter chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

extension Color {
    /// A pastel for dark mode that darkens in light mode, so it stays readable as text on a white card.
    var adaptive: Color {
        let pastel = UIColor(self)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? pastel : pastel.darkened(toContrast: 5.5) })
    }
}

private extension UIColor {
    /// Raises the saturation, because a darkened pastel looks grey. Then scales the colour towards black
    /// until it reaches `target` against white (WCAG 2 contrast).
    func darkened(toContrast target: CGFloat) -> UIColor {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return self }
        let grey = (red + green + blue) / 3
        func vivid(_ value: CGFloat) -> CGFloat { min(max(grey + (value - grey) * 1.9, 0), 1) }
        (red, green, blue) = (vivid(red), vivid(green), vivid(blue))
        func linear(_ value: CGFloat) -> CGFloat {
            let value = min(max(value, 0), 1)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        var scale: CGFloat = 1
        while scale > 0.05 {
            let luminance = 0.2126 * linear(red * scale) + 0.7152 * linear(green * scale) + 0.0722 * linear(blue * scale)
            if 1.05 / (luminance + 0.05) >= target { break }
            scale -= 0.02
        }
        return UIColor(red: red * scale, green: green * scale, blue: blue * scale, alpha: alpha)
    }
}
