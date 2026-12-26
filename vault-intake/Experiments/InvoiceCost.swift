// Run one path per process so peak memory is attributable to that path.
import AppKit
import PDFKit
import Vision

@main
enum InvoiceCost {
    enum Mode: String { case embedded, render, fast, fastSmall, accurate, document }
    enum Failure: Error { case arguments, fixture, render }

    static func main() async throws {
        guard CommandLine.arguments.count == 3, let mode = Mode(rawValue: CommandLine.arguments[1]) else {
            throw Failure.arguments
        }
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        let clock = ContinuousClock()
        var times: [Double] = []
        var found = 0, items = 0, falseFills = 0, tables = 0, pixels = 0
        var footerOnly = 0, headings = 0
        for pass in 0..<4 {
            for layout in ["plain", "grid"] {
                for variant in ["original", "reordered", "missing"] {
                    let url = folder.appending(path: "\(layout)-\(variant).pdf")
                    let start = clock.now
                    let image = try autoreleasepool { () throws -> CGImage? in
                        guard let pdf = PDFDocument(url: url), let page = pdf.page(at: 0),
                              page.string?.trimmingCharacters(in: .whitespacesAndNewlines) == "Page 1"
                        else { throw Failure.fixture }
                        if mode == .embedded { return nil }
                        return try withExtendedLifetime(pdf) {
                            let size = CGSize(width: 1800, height: 1800)
                            guard let image = page.thumbnail(of: size, for: .cropBox)
                                .cgImage(forProposedRect: nil, context: nil, hints: nil)
                            else { throw Failure.render }
                            return image
                        }
                    }
                    var lines: [String] = []
                    if let image {
                        pixels += image.width * image.height
                        let languages = ["de-DE", "en-US"].map { Locale.Language(identifier: $0) }
                        switch mode {
                        case .document:
                            var request = RecognizeDocumentsRequest()
                            request.textRecognitionOptions.recognitionLanguages = languages
                            for observation in try await request.perform(on: image) {
                                lines += observation.document.text.lines.map(\.transcript)
                                tables += observation.document.tables.count
                            }
                        case .fast, .fastSmall, .accurate:
                            var request = RecognizeTextRequest()
                            request.recognitionLanguages = languages
                            request.recognitionLevel = mode == .accurate ? .accurate : .fast
                            if mode == .fastSmall { request.minimumTextHeightFraction = 0.003 }
                            lines = try await request.perform(on: image).compactMap { $0.topCandidates(1).first?.string }
                        case .embedded, .render:
                            break
                        }
                    }
                    let elapsed = start.duration(to: clock.now).components
                    let ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
                    if pass == 0 && layout == "plain" && variant == "original" {
                        print(mode.rawValue, "first ms", ms)
                    }
                    if pass > 0 { times.append(ms) }
                    let text = lines.joined(separator: " ")
                    if text == "Page 1" { footerOnly += 1 }
                    if text.contains("Amount") { headings += 1 }
                    let expected = variant == "missing" ? ["EUR 120", "EUR 90"] : ["EUR 120", "EUR 90", "EUR 30"]
                    found += expected.filter { text.contains($0) }.count
                    items += text.ranges(of: "EUR 10").count
                    if variant == "missing" && text.contains("30") { falseFills += 1 }
                }
            }
        }
        print("warm pages", times.count, "mean ms", times.reduce(0, +) / Double(times.count))
        print("OCR footer only", footerOnly, "Amount headings", headings)
        print("pixels", pixels, "amount strings", found, "items", items, "false 30s", falseFills, "tables", tables)
    }
}
