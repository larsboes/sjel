import AppKit
import CryptoKit
import Foundation
import PDFKit
import Vision

public struct PDFIntake: Sendable {
    public static let maxPages = 150
    public static let maxBytes = 100 * 1024 * 1024
    public let sourceName: String
    public let sourceBytes: Data
    public let pages: [IntakePage]

    public enum Failure: LocalizedError {
        case invalidPDF, protectedPDF, tooLarge, tooManyPages, invalidPage, invalidCuts, writeFailed
        case noReadablePages, searchableExportUnavailable, searchableExportFailed

        public var errorDescription: String? {
            switch self {
            case .invalidPDF: "Could not read every page of this PDF."
            case .protectedPDF: "This PDF is encrypted or restricts copying or splitting."
            case .tooLarge: "Choose a PDF no larger than 100 MB."
            case .tooManyPages: "Choose a PDF with no more than \(PDFIntake.maxPages) pages."
            case .invalidPage: "Choose a physical page between 1 and the PDF page count."
            case .invalidCuts: "A split must be between two pages."
            case .writeFailed: "Could not write and verify every PDF part. No review folder was published."
            case .noReadablePages: "No readable text was found. Review the pages, or choose Export Without Adding OCR."
            case .searchableExportUnavailable:
                "PDFKit did not embed text. Install the optional OCRmyPDF tools, or choose Export Without Adding OCR."
            case .searchableExportFailed:
                "Could not verify embedded text on all readable pages. No review folder was published. Check that OCRmyPDF has German and English language support, or export without adding OCR."
            }
        }
    }

    public static func open(_ url: URL) async throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let (bytes, doc) = try loadDocument(url)
        var evidence: [IntakePage] = []
        for index in 0..<doc.pageCount {
            try Task.checkCancellation()
            guard let page = doc.page(at: index) else { throw Failure.invalidPDF }
            evidence.append(try await recognizePage(page, number: index + 1))
        }
        return Self(sourceName: url.lastPathComponent, sourceBytes: bytes, pages: evidence)
    }

    static func loadDocument(_ url: URL, selecting page: Int? = nil) throws -> (Data, PDFDocument) {
        let metadata = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard metadata.isRegularFile == true else { throw Failure.invalidPDF }
        guard (metadata.fileSize ?? 0) <= maxBytes else { throw Failure.tooLarge }
        let bytes = try Data(contentsOf: url)
        guard bytes.count <= maxBytes else { throw Failure.tooLarge }
        guard let doc = PDFDocument(data: bytes), doc.pageCount > 0 else { throw Failure.invalidPDF }
        guard !doc.isEncrypted, !doc.isLocked, doc.allowsCopying, doc.allowsDocumentAssembly else {
            throw Failure.protectedPDF
        }
        if let page {
            guard (1...doc.pageCount).contains(page) else { throw Failure.invalidPage }
        } else if doc.pageCount > maxPages {
            throw Failure.tooManyPages
        }
        return (bytes, doc)
    }

    static func recognizePage(_ page: PDFPage, number: Int) async throws -> IntakePage {
        if let text = readable(page.string) { return IntakePage(id: number, text: text, source: .embedded) }
        let scan = scanImage(page)
        let text = if let scan { readable(try? await recognize(scan)) } else { nil as String? }
        try Task.checkCancellation()
        return IntakePage(id: number, text: text ?? "", source: text == nil ? .unreadable : .vision)
    }

    static func scanImage(_ page: PDFPage) -> CGImage? {
        autoreleasepool {
            page.thumbnail(of: CGSize(width: 1800, height: 1800), for: .cropBox)
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    }

    static let languageIdentifiers = ["de-DE", "en-US"]
    static let languages = languageIdentifiers.map { Locale.Language(identifier: $0) }

    static func documents(in image: CGImage) async throws -> [DocumentObservation] {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.recognitionLanguages = languages
        return try await request.perform(on: image)
    }

    private static func recognize(_ image: CGImage) async throws -> String {
        if let observations = try? await documents(in: image),
           let text = readable(observations.flatMap { $0.document.text.lines.map(\.transcript) }
            .joined(separator: "\n")) { return text }
        try Task.checkCancellation()
        var request = RecognizeTextRequest()
        request.recognitionLanguages = languages
        return try await request.perform(on: image).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }

    private static func readable(_ text: String?) -> String? {
        guard let text, text.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        return text
    }

    struct Receipt: Codable {
        let source: String
        let sha256: String
        let parts: [Part]

        struct Part: Codable {
            let file: String
            let firstSourcePage: Int
            let lastSourcePage: Int
            let pagesWithoutVerifiedText: [Int]
        }
    }

    public func export(cuts: Set<Int>, to parent: URL, addingOCR: Bool) throws -> URL {
        try export(cuts: cuts, to: parent, addingOCR: addingOCR, ocrCommand: Self.ocrCommand())
    }

    func export(cuts: Set<Int>, to parent: URL, addingOCR: Bool, ocrCommand: URL?) throws -> URL {
        guard let ranges = FilingReview.parts(pageCount: pages.count, cuts: cuts) else { throw Failure.invalidCuts }
        guard !addingOCR || pages.contains(where: { $0.source != .unreadable }) else { throw Failure.noReadablePages }
        guard let source = PDFDocument(data: sourceBytes) else { throw Failure.invalidPDF }
        let scoped = parent.startAccessingSecurityScopedResource()
        defer { if scoped { parent.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        let stem = String((sourceName as NSString).deletingPathExtension.prefix(64))
        let name = "\(stem) – Review \(UUID().uuidString.prefix(8))"
        let destination = parent.appending(path: name, directoryHint: .isDirectory)
        let scratch = fm.temporaryDirectory.appending(path: "sjel-intake-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let bundle = scratch.appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: bundle, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

        var receipts: [Receipt.Part] = []
        for range in ranges {
            try Task.checkCancellation()
            let name = "Pages \(range.lowerBound)–\(range.upperBound).pdf"
            let output = bundle.appending(path: name)
            let part = PDFDocument()
            for (index, number) in range.enumerated() {
                guard let page = source.page(at: number - 1)?.copy() as? PDFPage else { throw Failure.writeFailed }
                part.insert(page, at: index)
            }
            let expectedText = range.filter { pages[$0 - 1].source != .unreadable }
            let hasScanText = expectedText.contains { pages[$0 - 1].source == .vision }
            let originalPart = scratch.appending(path: "part-\(range.lowerBound).pdf")
            guard part.write(to: originalPart) else { throw Failure.writeFailed }
            if addingOCR && hasScanText {
                // The reopened, unrendered file must actually contain text, not just show Live Text in a viewer.
                if let reopened = PDFDocument(url: originalPart),
                   reopened.write(to: output, withOptions: [.saveTextFromOCROption: true]),
                   let missing = try? Self.missingText(output, range: range),
                   !expectedText.contains(where: missing.contains) {
                    // PDFKit's output passed; do not start another OCR engine.
                } else {
                    if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
                    guard let ocrCommand else { throw Failure.searchableExportUnavailable }
                    try Self.runOCR(ocrCommand, input: originalPart, output: output)
                }
            } else {
                try fm.moveItem(at: originalPart, to: output)
            }
            let missing = try Self.missingText(output, range: range)
            if addingOCR && expectedText.contains(where: missing.contains) { throw Failure.searchableExportFailed }
            if missing.contains(where: { pages[$0 - 1].source == .embedded }) { throw Failure.writeFailed }
            receipts.append(Receipt.Part(file: name, firstSourcePage: range.lowerBound, lastSourcePage: range.upperBound,
                                         pagesWithoutVerifiedText: missing))
        }
        let digest = SHA256.hash(data: sourceBytes).map { String(format: "%02x", $0) }.joined()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(Receipt(source: sourceName, sha256: digest, parts: receipts))
            .write(to: bundle.appending(path: "source-pages.json"), options: .withoutOverwriting)
        try Task.checkCancellation()
        try fm.moveItem(at: bundle, to: destination)
        return destination
    }

    /// Adds a verified text layer to an already assembled working copy without opening a vault path.
    public static func searchableCopy(of bytes: Data) throws -> Data {
        guard bytes.count <= maxBytes, let source = PDFDocument(data: bytes),
              (1...maxPages).contains(source.pageCount), !source.isEncrypted, !source.isLocked,
              source.allowsCopying, source.allowsDocumentAssembly else { throw Failure.invalidPDF }
        let pages = (0..<source.pageCount).compactMap { source.page(at: $0) }
        guard pages.count == source.pageCount else { throw Failure.invalidPDF }
        if pages.allSatisfy({ readable($0.string) != nil }) { return bytes }
        guard let command = ocrCommand() else { throw Failure.searchableExportUnavailable }
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appending(path: "sjel-ocr-copy-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let input = scratch.appending(path: "input.pdf")
        let output = scratch.appending(path: "output.pdf")
        try bytes.write(to: input, options: .withoutOverwriting)
        try runOCR(command, input: input, output: output)
        let result = try Data(contentsOf: output, options: .mappedIfSafe)
        guard result.count <= maxBytes, let finished = PDFDocument(data: result),
              finished.pageCount == pages.count else { throw Failure.searchableExportFailed }
        for (index, original) in pages.enumerated() {
            guard let copied = finished.page(at: index),
                  readable(copied.string) != nil,
                  original.rotation == copied.rotation,
                  let a = original.pageRef, let b = copied.pageRef else { throw Failure.searchableExportFailed }
            let box = original.bounds(for: .cropBox)
            let newBox = copied.bounds(for: .cropBox)
            guard abs(box.width - newBox.width) < 0.25, abs(box.height - newBox.height) < 0.25 else {
                throw Failure.searchableExportFailed
            }
            if let fingerprint = ScanReview.scanImageHash(a) {
                guard fingerprint == ScanReview.scanImageHash(b) else { throw Failure.searchableExportFailed }
            } else {
                guard let digest = appearance(a), digest == appearance(b) else { throw Failure.searchableExportFailed }
            }
        }
        return result
    }

    private static func appearance(_ page: CGPDFPage) -> SHA256.Digest? {
        let dimension = 256
        let rect = CGRect(x: 0, y: 0, width: dimension, height: dimension)
        guard let context = CGContext(data: nil, width: dimension, height: dimension, bitsPerComponent: 8,
                                      bytesPerRow: dimension * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let pixels = context.data else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return SHA256.hash(data: Data(bytes: pixels, count: dimension * context.bytesPerRow))
    }

    private static func missingText(_ url: URL, range: ClosedRange<Int>) throws -> [Int] {
        guard let file = PDFDocument(url: url), file.pageCount == range.count else { throw Failure.writeFailed }
        return range.enumerated().compactMap { index, number in
            Self.readable(file.page(at: index)?.string) == nil ? number : nil
        }
    }

    static func ocrCommand() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/ocrmypdf", "/opt/homebrew/bin/ocrmypdf", "/usr/local/bin/ocrmypdf"]
            .first(where: FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
    }

    private static func runOCR(_ executable: URL, input: URL, output: URL) throws {
        let task = Process()
        task.executableURL = executable
        task.arguments = ["--mode", "skip", "-l", "deu+eng", "--rasterizer", "pypdfium", "--output-type", "pdf",
                          "--optimize", "0", "--jobs", "1", input.path, output.path]
        // Use the review's private scratch directory, not a shared /tmp OCR work tree.
        // Finder-launched apps don't receive Homebrew's PATH; don't pass unrelated secrets.
        task.environment = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                            "HOME": NSHomeDirectory(), "TMPDIR": input.deletingLastPathComponent().path]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { throw Failure.searchableExportFailed }
        task.waitUntilExit()
        guard task.terminationReason == .exit, task.terminationStatus == 0 else { throw Failure.searchableExportFailed }
    }
}
