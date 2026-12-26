import CoreGraphics
import CryptoKit
import Foundation
import Testing
@testable import VaultIntakeKit

struct PDFPageOverlapTests {
    @Test func keepsDocumentIdentitySeparateFromSharedAndRepeatedPages() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        func write(_ name: String, pages: [Int], title: String = "") throws {
            var box = CGRect(x: 0, y: 0, width: 120, height: 160)
            let context = try #require(CGContext(root.appending(path: name) as CFURL, mediaBox: &box,
                                                 [kCGPDFContextTitle: title] as CFDictionary))
            for mark in pages {
                context.beginPDFPage(nil)
                if mark > 0 {
                    context.setFillColor(gray: 0.2, alpha: 1)
                    context.fill(CGRect(x: 10 * mark, y: 40, width: 25, height: 45))
                }
                context.endPDFPage()
            }
            context.closePDF()
        }

        try write("source.pdf", pages: [1, 2])
        try FileManager.default.copyItem(at: root.appending(path: "source.pdf"), to: root.appending(path: "bytes.pdf"))
        try write("reading.pdf", pages: [1, 2], title: "Another title")
        try write("longer.pdf", pages: [1, 2, 3, 1, 0])
        try write("reordered.pdf", pages: [2, 1])
        try write("unrelated.pdf", pages: [3, 4])
        let result = try PDFPageOverlap.analyze(.init(root: root.path, source: "source.pdf", candidates: [
            "bytes.pdf", "reading.pdf", "longer.pdf", "reordered.pdf", "unrelated.pdf"
        ]))
        #expect(result.sourcePages == 2)
        #expect(result.checked == 5)
        let docs = Dictionary(uniqueKeysWithValues: result.documents.map { ($0.path, $0) })
        #expect(docs["bytes.pdf"]?.relation == .identicalBytes)
        #expect(docs["reading.pdf"]?.relation == .sameOrderedPages)
        #expect(docs["longer.pdf"]?.relation == .partialOverlap)
        #expect(docs["longer.pdf"]?.pages == 5)
        #expect(docs["longer.pdf"]?.unsharedPages == [3, 5])
        #expect(docs["reordered.pdf"]?.relation == .partialOverlap)
        #expect(docs["unrelated.pdf"] == nil)
        #expect(result.pages.first?.matches.filter { $0.path == "longer.pdf" }.map(\.page) == [1, 4])

        let repeated = try PDFPageOverlap.analyze(.init(root: root.path, source: "longer.pdf", candidates: []))
        #expect(repeated.pages.map(\.sourcePages) == [[1, 4]])
        #expect(repeated.unverifiedSourcePages == [5])

        let other = root.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try write("other/reading.pdf", pages: [1, 2], title: "Cross-root copy")
        let crossRoot = try PDFPageOverlap.analyze(.init(root: root.path, source: "source.pdf",
                                                          candidates: ["reading.pdf", "../bytes.pdf"], candidateRoot: other.path))
        #expect(crossRoot.checked == 1)
        #expect(crossRoot.skipped == 1)
        #expect(crossRoot.documents.first?.relation == .sameOrderedPages)

        let plain = root.appending(path: "source.pdf")
        let hash = try SHA256.hash(data: Data(contentsOf: plain)).map { String(format: "%02x", $0) }.joined()
        try FileManager.default.copyItem(at: plain, to: root.appending(path: hash))
        let blob = try PDFPageOverlap.analyze(.init(root: root.path, source: hash, candidates: ["reading.pdf"],
                                                     candidateRoot: other.path, sourceIsPDFBlob: true))
        #expect(blob.documents.first?.relation == .sameOrderedPages)
        let wrongHash = String(repeating: "0", count: hash.count)
        try FileManager.default.copyItem(at: plain, to: root.appending(path: wrongHash))
        for request in [
            PDFPageOverlap.Request(root: root.path, source: hash, candidates: []),
            PDFPageOverlap.Request(root: root.path, source: wrongHash, candidates: [], sourceIsPDFBlob: true)
        ] {
            #expect(throws: (any Error).self) { try PDFPageOverlap.analyze(request) }
        }

        let hold = root.appending(path: "_Credentials")
        try FileManager.default.createDirectory(at: hold, withIntermediateDirectories: false)
        try write("_Credentials/reading.pdf", pages: [1, 2])
        #expect(throws: (any Error).self) {
            try PDFPageOverlap.analyze(.init(root: root.path, source: "source.pdf",
                                             candidates: ["reading.pdf"], candidateRoot: hold.path))
        }
    }
}
