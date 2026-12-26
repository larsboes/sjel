import AppKit
import CryptoKit
import PDFKit
import Vision

/// A derivative of one immutable snapshot. Coordinates use the displayed crop box, origin at lower left.
public struct PDFReading: Encodable, Sendable {
    public enum Engine: Sendable { case automatic, vision, xbergEnglish, xbergGerman }

    struct Block: Encodable, Sendable {
        enum Kind: String, Encodable { case heading, paragraph, table }
        enum Method: String, Encodable { case embedded, vision, xberg }
        var kind: Kind
        let method: Method
        let bounds: CGRect?
        var text: String = ""
        var rows: [[String]] = []
        var confidence: Float?
        var cells: [[Cell]]?
        var unassignedTableLine: Bool?

        var plain: String {
            guard kind == .table else { return text }
            let embedded = cells?.joined().filter { $0.status == .conflict || $0.status == .typography }.map(\.embeddedText) ?? []
            return (rows.map { $0.joined(separator: " ") } + embedded).joined(separator: "\n")
        }
    }

    struct Page: Encodable, Sendable {
        let number: Int
        var blocks: [Block]
        var warnings: [String] = []
    }

    let source: URL
    let sha256: String
    let pages: [Page]

    public struct Snapshot: Encodable {
        let source: URL
        let sha256: String
        let bytes: Int
        let pageCount: Int
        let languages: [String]
        let system: String
        let visionRevision: String
    }

    private static func open(_ input: URL, page: Int?) throws -> (URL, Data, PDFDocument) {
        guard let url = admitted(input) else { throw Failure.unavailable }
        let (bytes, document) = try PDFIntake.loadDocument(url, selecting: page)
        return (url, bytes, document)
    }

    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// Check the same input boundaries as extraction without reading any page text.
    public static func snapshot(_ input: URL, page: Int? = nil) throws -> Snapshot {
        let (url, bytes, document) = try open(input, page: page)
        return Snapshot(source: url, sha256: digest(bytes), bytes: bytes.count, pageCount: document.pageCount,
                        languages: PDFIntake.languageIdentifiers, system: ProcessInfo.processInfo.operatingSystemVersionString,
                        visionRevision: String(describing: RecognizeDocumentsRequest().revision))
    }

    public static func read(_ input: URL, engine: Engine = .automatic, page number: Int? = nil) async throws -> Self {
        let (url, bytes, document) = try open(input, page: number)
        let pages: [Page]
        switch engine {
        case .automatic, .vision:
            var result: [Page] = []
            let indices = number.map { ($0 - 1)..<$0 } ?? (0..<document.pageCount)
            for index in indices {
                try Task.checkCancellation()
                guard let page = document.page(at: index) else { throw PDFIntake.Failure.invalidPDF }
                result.append(try await extract(page, number: index + 1, force: engine == .vision))
            }
            pages = result
        case .xbergEnglish, .xbergGerman:
            guard number == nil else { throw Failure.wholeDocumentEngine }
            pages = try xberg(bytes, count: document.pageCount, language: engine == .xbergGerman ? "deu" : "eng")
        }
        for page in pages {
            let item = IntakePage(id: page.number, text: page.blocks.map(\.plain).joined(separator: "\n"), source: .embedded)
            if FilingReview.hint(for: [item][...])?.destination == "Identity (handle privately)" {
                throw ScanReview.ReviewFailure.possibleAccessBoundary
            }
        }
        return Self(source: url, sha256: digest(bytes), pages: pages)
    }

    enum Failure: LocalizedError {
        case unavailable, xberg, wholeDocumentEngine
        var errorDescription: String? {
            switch self {
            case .wholeDocumentEngine: "Xberg reads the entire PDF. Use automatic mode or Vision for one page."
            case .unavailable: "Choose an admitted local PDF. Check its path, download status, size and permissions."
            case .xberg: "Local Xberg failed or did not return one numbered result per page."
            }
        }
    }

    private static func admitted(_ input: URL) -> URL? {
        let path = input.path
        guard input.isFileURL, input.host == nil || input.host == "", !PDFPageOverlap.protectedPath(path),
              !path.localizedCaseInsensitiveContains("credentials"),
              !path.lowercased().contains("/areas/identity/"),
              !path.lowercased().contains("/resources/inbox/from sjel/identity/"),
              !path.split(separator: "/").contains("..") else { return nil }
        // Only canonicalize the system aliases. Never resolve a user-provided link to admit it.
        let absolute = path.hasPrefix("/tmp/") || path.hasPrefix("/var/") ? "/private" + path : path
        var parent = ""
        for part in absolute.split(separator: "/").dropLast() {
            guard !part.hasPrefix("."), part.lowercased() != "_private" else { return nil }
            parent += "/" + part
            var info = stat()
            guard lstat(parent, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_flags & 0x4000_0000 == 0 else { return nil }
        }
        return ScanReview.localPDF(String(absolute.dropFirst()), root: URL(fileURLWithPath: "/", isDirectory: true))
    }

    private static func extract(_ page: PDFPage, number: Int, force: Bool) async throws -> Page {
        let lines = force ? [] : autoreleasepool { embedded(page) }
        // PDFKit can represent an entire graphic as one object replacement character.
        // Its box is not evidence that the underlying words are already covered.
        let hasObjects = lines.contains { $0.text.contains("\u{fffc}") }
        let native = hasObjects ? lines.compactMap { line -> Block? in
            var clean = line
            clean.text = line.text.replacingOccurrences(of: "\u{fffc}", with: " ").trimmingCharacters(in: .whitespaces)
            return clean.text.isEmpty ? nil : clean
        } : lines
        let body = native.contains { block in
            guard let box = block.bounds else { return false }
            return (0.12...0.88).contains(box.midY)
        }
        if !force && body && !hasObjects && !hasArtwork(page) {
            return Page(number: number, blocks: paragraphs(native))
        }
        guard let image = PDFIntake.scanImage(page) else {
            return Page(number: number, blocks: native, warnings: ["Could not render the page. Check the original."])
        }
        let observations = try await PDFIntake.documents(in: image)
        let recognized = observations.flatMap { visionBlocks($0.document) }
        guard !recognized.isEmpty else {
            return Page(number: number, blocks: native, warnings: ["Vision found no readable text. Check the original."])
        }
        var result = Page(number: number, blocks: native)
        if hasObjects { result.warnings.append("Embedded object detected. Check the OCR against the page.") }
        for block in recognized {
            guard let box = block.bounds else { continue }
            if block.kind != .table && native.contains(where: {
                guard let other = $0.bounds else { return false }
                let overlap = other.insetBy(dx: -0.005, dy: -0.005).intersection(box)
                return !overlap.isNull && overlap.width >= min(other.width, box.width) * 0.8
                    && overlap.height >= min(other.height, box.height) * 0.5
                    && other.insetBy(dx: -0.005, dy: -0.005).contains(CGPoint(x: box.midX, y: box.midY))
            }) { continue }
            result.blocks.append(block)
        }
        result.reconcileTables()
        let mixed = !native.isEmpty && result.blocks.contains { $0.method == .vision }
        if mixed { result.warnings.append("Mixed embedded text and OCR. Check coverage and reading order.") }
        if mixed || native.isEmpty {
            result.blocks = readingOrder(result.blocks, warnings: &result.warnings)
        }
        result.blocks = paragraphs(result.blocks)
        if result.blocks.contains(where: { $0.kind == .table }) {
            result.warnings.append("Verify table cells. The first row is displayed as the header.")
        }
        return result
    }

    private static func hasArtwork(_ page: PDFPage) -> Bool {
        var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
        guard let dict = page.pageRef?.dictionary,
              CGPDFDictionaryGetDictionary(dict, "Resources", &resources), let resources else { return true }
        return CGPDFDictionaryGetDictionary(resources, "XObject", &objects)
    }

    private static func embedded(_ page: PDFPage) -> [Block] {
        let crop = page.bounds(for: .cropBox)
        guard let ref = page.pageRef, !crop.isEmpty else { return [] }
        let transform = ref.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: 1, height: 1),
                                                rotate: 0, preserveAspectRatio: false)
        let lines = page.selection(for: crop)?.selectionsByLine() ?? []
        let sizes = lines.map { $0.bounds(for: page).height }
        let median = sizes.sorted().dropFirst(sizes.count / 2).first ?? 0
        return lines.enumerated().compactMap { i, line in
            guard let text = line.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            let heading = median > 0 && sizes[i] >= 1.25 * median && text.count < 120
            return Block(kind: heading ? .heading : .paragraph, method: .embedded,
                         bounds: line.bounds(for: page).applying(transform), text: text)
        }
    }

    private static func visionBlocks(_ doc: DocumentObservation.Container) -> [Block] {
        var blocks = doc.tables.compactMap { table -> Block? in
            let rows = table.rows.map { $0.map { $0.content.text.transcript.trimmingCharacters(in: .whitespacesAndNewlines) } }
            guard rows.contains(where: { $0.contains(where: { !$0.isEmpty }) }) else { return nil }
            let cells = table.rows.map { row in
                row.map { Cell(bounds: $0.content.boundingRegion.boundingBox.cgRect,
                               spansCells: $0.rowRange.count > 1 || $0.columnRange.count > 1) }
            }
            return Block(kind: .table, method: .vision, bounds: table.boundingRegion.boundingBox.cgRect,
                         rows: rows, cells: cells)
        }
        let tables = blocks.compactMap(\.bounds)
        for line in doc.text.lines {
            let box = line.boundingBox.cgRect
            guard !tables.contains(where: { $0.contains(CGPoint(x: box.midX, y: box.midY)) }) else { continue }
            let title = box.midY > 0.8 && line.transcript == doc.title?.transcript
            blocks.append(Block(kind: title ? .heading : .paragraph, method: .vision, bounds: box,
                                text: line.transcript, confidence: line.confidence))
        }
        return blocks
    }

    // OCR boxes on one printed baseline differ slightly in height. Group before sorting left to right.
    private static func readingOrder(_ blocks: [Block], warnings: inout [String]) -> [Block] {
        var bands: [[Block]] = []
        for block in blocks.sorted(by: { ($0.bounds?.maxY ?? 0) > ($1.bounds?.maxY ?? 0) }) {
            if let first = bands.last?.first, let a = first.bounds, let b = block.bounds,
               first.kind != .table, block.kind != .table, abs(a.midY - b.midY) < min(a.height, b.height) / 2 {
                bands[bands.count - 1].append(block)
            } else {
                bands.append([block])
            }
        }
        if bands.contains(where: { $0.count > 1 }) {
            warnings.append("Text aligned by position. Check columns against the original.")
        }
        return bands.flatMap { band -> [Block] in
            guard band.count > 1 else { return band }
            // An isolated title guess can be the first cell of a borderless row.
            return band.sorted { ($0.bounds?.minX ?? 0) < ($1.bounds?.minX ?? 0) }.map { block in
                var line = block
                line.kind = .paragraph
                return line
            }
        }
    }

    private static func paragraphs(_ blocks: [Block]) -> [Block] {
        var result: [Block] = []
        var previous: CGRect?
        for block in blocks {
            defer { previous = block.bounds }
            if let last = result.last, last.kind == .paragraph, block.kind == .paragraph,
               last.method == block.method, last.unassignedTableLine != true, block.unassignedTableLine != true,
               let a = previous, let b = block.bounds,
               let bounds = last.bounds {
                let height = min(a.height, b.height)
                let aligned = abs(a.midY - b.midY) < height / 2 && b.midX > a.midX
                let wrapped = abs(a.minX - b.minX) < 0.02 && a.midY > b.midY
                    && a.minY - b.maxY < 0.55 * height && a.width > 0.45
                if aligned || wrapped {
                    result[result.count - 1] = Block(kind: .paragraph, method: last.method,
                        bounds: bounds.union(b), text: last.text + " " + block.text,
                        confidence: last.confidence.map { min($0, block.confidence ?? $0) })
                    continue
                }
            }
            result.append(block)
        }
        return result
    }
}
