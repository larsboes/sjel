import AppKit
import CryptoKit
import Foundation
import PDFKit

/// Evidence for indexing readings. A page hit is not permission to rewrite or remove an original.
public enum PDFPageOverlap {
    public struct Request: Codable {
        public let root: String
        public let source: String
        public let candidates: [String]
        /// An explicit second root for a read-only comparison between admitted collections.
        public let candidateRoot: String?
        public let sourceIsPDFBlob: Bool?

        public init(root: String, source: String, candidates: [String], candidateRoot: String? = nil,
                    sourceIsPDFBlob: Bool? = nil) {
            self.root = root
            self.source = source
            self.candidates = candidates
            self.candidateRoot = candidateRoot
            self.sourceIsPDFBlob = sourceIsPDFBlob
        }
    }

    public struct Plan: Codable {
        public let sourcePages: Int
        public let checked: Int
        public let skipped: Int
        public let documents: [Document]
        public let pages: [PageGroup]
        /// Blank or unrenderable pages are not asserted to be shared across files.
        public let unverifiedSourcePages: [Int]
    }

    public struct Document: Codable {
        public let path: String
        public let pages: Int
        public let relation: Relation
        public let unsharedPages: [Int]
    }

    public enum Relation: String, Codable {
        case identicalBytes, sameOrderedPages, partialOverlap
    }

    public struct Occurrence: Codable {
        public let path: String
        public let page: Int
    }

    public struct PageGroup: Codable {
        public let sourcePages: [Int]
        public let matches: [Occurrence]
    }

    // Read-only rendering and streaming hashes don't require loading the PDF into Data.
    private static let maxFileBytes = 512 * 1_024 * 1_024
    private static let maxCandidatePages = 800
    private static let maxCandidates = 40
    private static let renderSide = 1_200

    public static func analyze(_ request: Request) throws -> Plan {
        guard let root = fileRoot(request.root),
              let candidateRoot = fileRoot(request.candidateRoot ?? request.root),
              let source = try open(request.source, root: root, contentAddressed: request.sourceIsPDFBlob == true) else {
            throw PDFIntake.Failure.invalidPDF
        }
        let original = try fingerprints(source.pdf)
        let sourceSize = try source.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        var sourceHash: SHA256.Digest?
        var hits: [Signature: [Occurrence]] = [:]
        let sourcePages = Dictionary(grouping: original.indices.compactMap { index in
            original[index].map { ($0, index + 1) }
        }, by: \.0)
        var documents: [Document] = []
        var seen: Set<URL> = [source.url]
        var checked = 0, skipped = 0, budget = maxCandidatePages
        for path in request.candidates {
            try Task.checkCancellation()
            guard checked < maxCandidates, let candidate = try open(path, root: candidateRoot),
                  seen.insert(candidate.url).inserted, candidate.pdf.pageCount <= budget else {
                skipped += 1
                continue
            }
            let count = candidate.pdf.pageCount
            budget -= count
            checked += 1
            let candidateSize = try candidate.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            let sameBytes: Bool
            if count == original.count, let sourceSize, candidateSize == sourceSize {
                if sourceHash == nil { sourceHash = try digest(source.url) }
                sameBytes = try digest(candidate.url) == sourceHash
            } else {
                sameBytes = false
            }
            let signatures = sameBytes ? original : try fingerprints(candidate.pdf)
            var unshared: [Int] = []
            for (index, sig) in signatures.enumerated() {
                if let sig, sourcePages[sig] != nil {
                    hits[sig, default: []].append(.init(path: path, page: index + 1))
                } else if !sameBytes {
                    unshared.append(index + 1)
                }
            }
            if sameBytes || unshared.count < count {
                let sameOrder = signatures.count == original.count && !original.contains(nil) && signatures == original
                documents.append(.init(path: path, pages: count,
                                       relation: sameBytes ? .identicalBytes : (sameOrder ? .sameOrderedPages : .partialOverlap),
                                       unsharedPages: unshared))
            }
        }
        let groups = sourcePages.compactMap { key, entries -> PageGroup? in
            let matches = hits[key, default: []]
            guard !matches.isEmpty || entries.count > 1 else { return nil }
            return .init(sourcePages: entries.map(\.1), matches: matches)
        }.sorted { $0.sourcePages[0] < $1.sourcePages[0] }
        return .init(sourcePages: original.count, checked: checked, skipped: skipped,
                     documents: documents, pages: groups,
                     unverifiedSourcePages: original.indices.filter { original[$0] == nil }.map { $0 + 1 })
    }

    static func protectedPath(_ path: String) -> Bool {
        let denied: Set<Substring> = ["credentials", "_credentials", "secret", "secrets", ".secrets", "vaultwarden"]
        return path.precomposedStringWithCanonicalMapping.lowercased().split(separator: "/").contains(where: denied.contains)
    }

    private static func fileRoot(_ path: String) -> URL? {
        guard !protectedPath(path) else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        return protectedPath(url.path) ? nil : url
    }

    private static func open(_ path: String, root: URL, contentAddressed: Bool = false) throws -> (url: URL, pdf: PDFDocument)? {
        guard !protectedPath(path), let url = ScanReview.localPDF(path, root: root, maxBytes: maxFileBytes,
                                                                  contentAddressed: contentAddressed) else { return nil }
        if contentAddressed {
            let hash = try digest(url).map { String(format: "%02x", $0) }.joined()
            guard hash == url.lastPathComponent else { return nil }
        }
        guard let pdf = PDFDocument(url: url),
              !pdf.isLocked, !pdf.isEncrypted, pdf.allowsCopying,
              (1...PDFIntake.maxPages).contains(pdf.pageCount) else { return nil }
        return (url, pdf)
    }

    private static func digest(_ url: URL) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize()
    }

    private struct Signature: Hashable {
        let appearance: SHA256.Digest
        let text: SHA256.Digest
        let width: CGFloat
        let height: CGFloat
        let rotation: Int
    }

    private static func fingerprints(_ pdf: PDFDocument) throws -> [Signature?] {
        try (0..<pdf.pageCount).map { index in
            try Task.checkCancellation()
            return autoreleasepool {
                guard let page = pdf.page(at: index) else { return nil }
                let size = page.bounds(for: .cropBox).size
                let text = (page.string ?? "").precomposedStringWithCanonicalMapping
                let target = CGSize(width: renderSide, height: renderSide)
                guard let image = page.thumbnail(of: target, for: .cropBox)
                    .cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let color = CGColorSpace(name: CGColorSpace.sRGB),
                      let context = CGContext(data: nil, width: image.width, height: image.height,
                                              bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                              space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                      let bytes = context.data else { return nil }
                let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                context.setFillColor(.white)
                context.fill(rect)
                context.draw(image, in: rect)
                let rgbx = UnsafeRawBufferPointer(start: bytes, count: image.height * context.bytesPerRow)
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !stride(from: 0, to: rgbx.count, by: 4).contains(where: {
                       rgbx[$0] < 248 || rgbx[$0 + 1] < 248 || rgbx[$0 + 2] < 248
                   }) { return nil }
                var appearance = SHA256()
                appearance.update(bufferPointer: rgbx)
                return .init(appearance: appearance.finalize(), text: SHA256.hash(data: Data(text.utf8)),
                             width: size.width, height: size.height, rotation: page.rotation)
            }
        }
    }
}
