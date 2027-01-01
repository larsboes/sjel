import AppKit
import CoreText
import CryptoKit
import Foundation
import PDFKit
import Testing
import Vision
@testable import VaultIntakeKit

@Suite struct PDFIntakeTests {
    @Test func textPDFUsesEmbeddedTextAndExportsWithoutOCR() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "Invoice.pdf")
        let before = try digitallyBorn(["Invoice: insurance payment", "Page 1 of 1"])
        try before.write(to: source)

        let packet = try await PDFIntake.open(source)
        #expect(packet.pages.map(\.source) == [.embedded])
        #expect(FilingReview.hint(for: packet.pages[...])?.destination == "~/Documents/Finance")
        #expect(FilingReview.cuts(in: packet.pages).isEmpty)
        let exported = try packet.export(cuts: [], to: root, addingOCR: true, ocrCommand: nil)
        let receipt = try readReceipt(exported)
        #expect(receipt.source == "Invoice.pdf")
        #expect(receipt.sha256 == SHA256.hash(data: before).map { String(format: "%02x", $0) }.joined())
        #expect(receipt.parts.count == 1)
        let part = try #require(receipt.parts.first)
        #expect(part.pagesWithoutVerifiedText.isEmpty)
        let copy = try #require(PDFDocument(url: exported.appending(path: part.file)))
        #expect(copy.pageCount == 1)
        #expect(try #require(copy.page(at: 0)?.string).contains("Invoice"))
        #expect(try Data(contentsOf: source) == before)
    }

    @Test func scannedGermanPDFShowsEvidenceAndHonestExportStatus() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "Scan.pdf")
        let doc = PDFDocument()
        doc.insert(try bitmapPage(["Rechnung Nr. 42", "Versicherung und Überweisung", "Seite 1 von 1"]), at: 0)
        #expect(doc.write(to: source))

        let packet = try await PDFIntake.open(source)
        let page = try #require(packet.pages.first)
        #expect(page.source == .vision)
        #expect(page.text.contains("Rechnung"))
        let hint = try #require(FilingReview.hint(for: packet.pages[...]))
        #expect(hint.destination == "~/Documents/Finance")
        #expect(hint.page == 1)
        #expect(page.text.contains(hint.excerpt))

        let output = try packet.export(cuts: [], to: root, addingOCR: false, ocrCommand: nil)
        let part = try #require(readReceipt(output).parts.first)
        #expect(part.pagesWithoutVerifiedText == [1])
        // Whether native embedding succeeds depends on the OS. If it fails, don't publish an empty text layer.
        do {
            let native = try packet.export(cuts: [], to: root, addingOCR: true, ocrCommand: nil)
            let nativePart = try #require(readReceipt(native).parts.first)
            #expect(nativePart.pagesWithoutVerifiedText.isEmpty)
        } catch PDFIntake.Failure.searchableExportUnavailable {
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
        }
    }

    @Test func mixedBundleSuggestsOnlySupportedCutAndPreservesEveryPage() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "Bundle.pdf")
        let doc = PDFDocument()
        doc.insert(try textPage(["Invoice details", "Page 1 of 2"]), at: 0)
        doc.insert(try bitmapPage(["Rechnung und Versicherung", "Seite 2 von 2"]), at: 1)
        let lastPage = try textPage(["Bahn Fernverkehr Fahrkarte", "Seite 1 von 1"])
        lastPage.rotation = 90
        doc.insert(lastPage, at: 2)
        #expect(doc.write(to: source))
        let original = try Data(contentsOf: source)

        let packet = try await PDFIntake.open(source)
        #expect(packet.pages.map(\.source) == [.embedded, .vision, .embedded])
        let proposals = FilingReview.cuts(in: packet.pages)
        #expect(proposals.map(\.id) == [2])
        #expect(proposals.first?.reason.contains("Seite 1 von 1") == true)
        #expect(FilingReview.hint(for: packet.pages[2...])?.destination == "~/Documents/Travel")
        #expect(FilingReview.parts(pageCount: 3, cuts: []) == [1...3])
        #expect(FilingReview.parts(pageCount: 3, cuts: [3]) == nil)
        #expect(throws: PDFIntake.Failure.invalidCuts) {
            try packet.export(cuts: [0], to: root, addingOCR: false, ocrCommand: nil)
        }

        let output = try packet.export(cuts: [2], to: root, addingOCR: false, ocrCommand: nil)
        let receipt = try readReceipt(output)
        #expect(receipt.parts.map { $0.firstSourcePage...$0.lastSourcePage } == [1...2, 3...3])
        #expect(receipt.parts.map(\.pagesWithoutVerifiedText) == [[2], []])
        let first = try #require(PDFDocument(url: output.appending(path: receipt.parts[0].file)))
        let second = try #require(PDFDocument(url: output.appending(path: receipt.parts[1].file)))
        #expect(first.pageCount == 2)
        #expect(second.pageCount == 1)
        #expect(second.page(at: 0)?.rotation == 90)
        #expect(second.page(at: 0)?.bounds(for: .mediaBox) == lastPage.bounds(for: .mediaBox))
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func blankPageDoesNotGetAFalseSearchableExport() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "Blank.pdf")
        try digitallyBorn([]).write(to: source)
        let packet = try await PDFIntake.open(source)
        #expect(packet.pages.map(\.source) == [.unreadable])
        #expect(FilingReview.hint(for: packet.pages[...]) == nil)
        #expect(throws: PDFIntake.Failure.noReadablePages) {
            try packet.export(cuts: [], to: root, addingOCR: true, ocrCommand: nil)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["Blank.pdf"])
    }

    @Test func readingCopyKeepsPageLinksAndTreatsSourceTextAsData() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "Invoice #2 (copy).pdf")
        let bytes = try digitallyBorn(["# Report", "![track](https://example.org/a)", "[[link]]", "<script>"])
        try bytes.write(to: url)
        let result = try await PDFReading.read(url)
        #expect(result.pages.count == 1)
        #expect(result.pages[0].blocks.allSatisfy { $0.method == .embedded && $0.bounds != nil })
        #expect(result.markdown.contains("%232"))
        #expect(result.markdown.contains("#page=1"))
        #expect(!result.markdown.contains("![track]"))
        #expect(!result.markdown.contains("[[link]]"))
        #expect(!result.markdown.contains("<script>"))
        #expect(result.sha256 == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        #expect(try Data(contentsOf: url) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [url.lastPathComponent])
    }

    @Test func readingCopyRoutesMixedPagesWithoutDuplicatingText() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "mixed.pdf")
        let doc = PDFDocument()
        let rows = [["Balance", ""], ["Total", "EUR 120"], ["Paid", "EUR 90"]]
        let scan = try #require(PDFDocument(data: invoicePDF(rows, ruled: true)))
        doc.insert(try #require(scan.page(at: 0)), at: 0)
        doc.insert(try bitmapPage([]), at: 1)
        doc.insert(try textPage(["Native body", "Second line"]), at: 2)
        try #require(doc.write(to: url))
        let result = try await PDFReading.read(url)
        try #require(result.pages.count == 3)
        let table = try #require(result.pages[0].blocks.first { $0.kind == .table })
        #expect(table.rows == [["Item", "Amount"]] + rows)
        #expect(table.method == .vision)
        #expect(table.bounds != nil)
        #expect(table.cells?[1][1].bounds.isEmpty == false)
        #expect(table.cells?[1][1].status == .ocrOnly)
        #expect(result.markdown.contains("| Balance |  |"))
        #expect(result.markdown.contains("| --- | --- |"))
        #expect(result.markdown.components(separatedBy: "EUR 120").count == 2)
        #expect(!result.markdown.contains("EUR 30"))
        #expect(result.pages[1].blocks.isEmpty)
        #expect(!result.pages[1].warnings.isEmpty)
        #expect(result.markdown.contains("#page=2"))
        #expect(result.markdown.contains("#page=3"))
        #expect(result.pages[2].blocks.allSatisfy { $0.method == .embedded })
        #expect(result.markdown.components(separatedBy: "Native body").count == 2)
    }

    @Test func readingCopyExtractsOnlyTheSelectedPhysicalPage() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "selection.pdf")
        let doc = PDFDocument()
        for (index, label) in ["Before", "Selected", "After"].enumerated() {
            doc.insert(try textPage([label]), at: index)
        }
        try #require(doc.write(to: url))
        let snapshot = try PDFReading.snapshot(url, page: 2)
        let result = try await PDFReading.read(url, page: 2)
        #expect(snapshot.pageCount == 3)
        #expect(snapshot.sha256 == result.sha256)
        #expect(snapshot.source == result.source)
        #expect(!snapshot.visionRevision.isEmpty)
        #expect(throws: PDFIntake.Failure.invalidPage) { try PDFReading.snapshot(url, page: 4) }
        #expect(result.pages.map(\.number) == [2])
        #expect(result.markdown.contains("#page=2"))
        #expect(result.markdown.contains("Selected"))
        #expect(!result.markdown.contains("Before"))
        #expect(!result.markdown.contains("After"))
        for number in [0, -1, 4, Int.max] {
            await #expect(throws: PDFIntake.Failure.invalidPage) {
                try await PDFReading.read(url, page: number)
            }
        }
        await #expect(throws: PDFReading.Failure.wholeDocumentEngine) {
            try await PDFReading.read(url, engine: .xbergEnglish, page: 2)
        }
    }

    @Test func readingCopyLimitsWorkRatherThanSinglePageSourceLength() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "long.pdf")
        let doc = PDFDocument()
        let last = PDFIntake.maxPages + 1
        for number in 1...last {
            doc.insert(try textPage(["Page number \(number)"]), at: number - 1)
        }
        try #require(doc.write(to: url))
        await #expect(throws: PDFIntake.Failure.tooManyPages) { try await PDFIntake.open(url) }
        await #expect(throws: PDFIntake.Failure.tooManyPages) { try await PDFReading.read(url) }
        #expect(throws: PDFIntake.Failure.tooManyPages) { try PDFReading.snapshot(url) }
        let selected = try PDFReading.snapshot(url, page: last)
        #expect(selected.pageCount == last)
        let single = try await PDFReading.read(url, page: last)
        #expect(single.pages.map(\.number) == [last])
        #expect(single.markdown.contains("Page number \(last)"))
    }

    @Test func readingCopyDoesNotTreatAnObjectMarkerAsTextCoverage() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "object.pdf")
        try digitallyBorn(["Short title", "\u{fffc}"]).write(to: url)
        let doc = try #require(PDFDocument(url: url))
        #expect(doc.page(at: 0)?.string?.contains("\u{fffc}") == true)
        let result = try await PDFReading.read(url)
        #expect(!result.markdown.contains("\u{fffc}"))
        #expect(result.markdown.contains("Short title"))
        #expect(!result.pages[0].warnings.isEmpty)
    }

    @Test func readingCopyReconcilesWholeCellsWithoutDiscardingConflicts() throws {
        typealias Block = PDFReading.Block
        let box = CGRect(x: 0.1, y: 0.3, width: 0.8, height: 0.6)
        func cell(_ x: CGFloat, _ y: CGFloat) -> PDFReading.Cell {
            .init(bounds: CGRect(x: x, y: y, width: 0.4, height: 0.3))
        }
        let table = Block(kind: .table, method: .vision, bounds: box,
                          rows: [["Items already paid", "12.00"], ["12.00", "12.00"]],
                          cells: [[cell(0.1, 0.6), cell(0.5, 0.6)], [cell(0.1, 0.3), cell(0.5, 0.3)]])
        func line(_ value: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat = 0.2) -> Block {
            Block(kind: .paragraph, method: .embedded,
                  bounds: CGRect(x: x, y: y, width: width, height: 0.04), text: value)
        }
        let lines = [line("paid", 0.2, 0.68), line("12.00", 0.6, 0.8),
                     line("Items  already", 0.2, 0.8), line("12.00", 0.2, 0.4),
                     line("-12.00", 0.6, 0.4), line("Items already paid", 0.2, 0.1)]
        var page = PDFReading.Page(number: 7, blocks: lines + [table])
        page.reconcileTables()
        let cells = try #require(page.blocks.last?.cells)
        #expect(cells.flatMap { $0.map(\.status) } == [.agreement, .agreement, .agreement, .conflict])
        #expect(cells[0][0].native.map(\.text) == ["Items  already", "paid"])
        #expect(cells[1][1].native.first?.text == "-12.00")
        #expect(page.blocks.last?.plain.contains("-12.00") == true)
        #expect(page.blocks.map(\.text) == ["Items already paid", ""])
        let markdown = PDFReading(source: URL(fileURLWithPath: "/tmp/example.pdf"),
                                  sha256: "fixture", pages: [page]).markdown
        #expect(markdown.components(separatedBy: "Items already paid").count == 3)
        #expect(markdown.contains("| 12.00 | **Review R2C2** |"))
        #expect(markdown.contains("**PDF:** \\-12.00"))
        #expect(markdown.contains("**OCR:** 12.00"))
        #expect(markdown.contains("#page=7"))
        let assigned = cells.joined().flatMap(\.native)
        #expect(assigned.map(\.index).sorted() == Array(0..<5))
        #expect(assigned.allSatisfy { lines[$0.index].text == $0.text && lines[$0.index].bounds == $0.bounds })

        let crossing = line("Items already paid 12.00", 0.2, 0.7, 0.6)
        let grazing = line("12.00", 0.2, 0.28)
        var uncertain = PDFReading.Page(number: 1, blocks: [crossing, grazing, table])
        uncertain.reconcileTables()
        #expect(uncertain.blocks.count == 3)
        #expect(!uncertain.warnings.isEmpty)
        #expect(uncertain.blocks.last?.cells?.joined().allSatisfy { $0.native.isEmpty } == true)
        var overlapping = PDFReading.Page(number: 1, blocks: [lines[1], table, table])
        overlapping.reconcileTables()
        #expect(overlapping.blocks.count == 3)
        var merged = table
        merged.cells?[0][1].spansCells = true
        var spanning = PDFReading.Page(number: 1, blocks: [lines[1], merged])
        spanning.reconcileTables()
        #expect(spanning.blocks.first?.unassignedTableLine == true)
        let copy = PDFReading(source: URL(fileURLWithPath: "/tmp/example.pdf"), sha256: "fixture", pages: [spanning])
        #expect(copy.markdown.contains("> **Unassigned PDF line:** 12.00"))
    }

    @Test func readingCopyFlagsAStaleSelectableAmountOnAScan() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "layer.pdf")
        let rows = [["Total", "EUR 120"], ["Paid", "EUR 90"], ["Balance", ""]]
        try invoicePDF(rows, ruled: true, embeddedAmounts: ["EUR -120", "EUR 90"]).write(to: url)
        let result = try await PDFReading.read(url)
        let table = try #require(result.pages.first?.blocks.first { $0.kind == .table })
        let cells = try #require(table.cells)
        #expect(cells[1][1].status == .conflict)
        #expect(cells[1][1].native.first?.text == "EUR -120")
        #expect(table.rows[1][1] == "EUR 120")
        #expect(cells[2][1].status == .agreement)
        #expect(result.markdown.components(separatedBy: "EUR 90").count == 2)
        #expect(result.markdown.contains("| Total | **Review R2C2** |"))
        #expect(result.markdown.contains("**PDF:** EUR -120"))
        #expect(result.markdown.contains("**OCR:** EUR 120"))
        #expect(result.markdown.contains("| Balance |  |"))
    }

    private func comparedCell(pdf: String, ocr: String) -> PDFReading.Page {
        let box = CGRect(x: 0, y: 0, width: 1, height: 1)
        let native = PDFReading.Block(kind: .paragraph, method: .embedded, bounds: box, text: pdf)
        let table = PDFReading.Block(kind: .table, method: .vision, bounds: box,
                                     rows: [[ocr]], cells: [[.init(bounds: box)]])
        var page = PDFReading.Page(number: 1, blocks: [native, table])
        page.reconcileTables()
        return page
    }

    @Test func readingCopyKeepsPDFStyleForWordApostrophes() throws {
        for (pdf, ocr) in [("It’s Elena’s", "It's Elena's"), ("d'été", "d’été")] {
            let page = comparedCell(pdf: pdf, ocr: ocr)
            let block = try #require(page.blocks.first)
            let cell = try #require(block.cells?[0][0])
            #expect(cell.status == .typography)
            #expect(cell.embeddedText == pdf)
            #expect(block.rows == [[ocr]])
            #expect(block.plain.contains(pdf))
            #expect(page.warnings.isEmpty)
            let copy = PDFReading(source: URL(fileURLWithPath: "/tmp/example.pdf"), sha256: "fixture", pages: [page])
            #expect(copy.markdown.contains("| \(pdf) |"))
            #expect(!copy.markdown.contains("Review"))
        }
    }

    @Test func readingCopyDoesNotNormalizeAwayCellDifferences() {
        for (pdf, ocr) in [("-12", "12"), ("12", "112"), ("1.20", "1,20"), ("2²", "22"),
                           ("A", "a"), ("A", ""), ("−12", "-12"), ("A|B", "A B"),
                           ("we’re", "were"), ("don’t", "Don't"), ("we’re", "we′re"),
                           ("6’2", "6'2"), ("‘Hi’", "'Hi'"), ("l’été", "l`été"),
                           ("nowhere", "now here"), ("it’s -1", "it's 1"), ("a’b", "a'b c")] {
            let page = comparedCell(pdf: pdf, ocr: ocr)
            #expect(page.blocks.last?.cells?[0][0].status == .conflict)
            #expect(page.blocks.last?.cells?[0][0].native.first?.text == pdf)
        }
    }

    @Test func readingCopyKeepsNativeTextBesideDecoration() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "decorated.pdf")
        let bitmap = try #require(CGContext(data: nil, width: 720, height: 420, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 720, height: 420))
        bitmap.setFillColor(gray: 0, alpha: 1)
        bitmap.fillEllipse(in: CGRect(x: 30, y: 300, width: 40, height: 40))
        let image = try #require(bitmap.makeImage())
        let bytes = try digitallyBorn(["Native letter", "This text must only occur once."], body: image)
        try bytes.write(to: url)
        let result = try await PDFReading.read(url)
        #expect(result.markdown.components(separatedBy: "Native letter").count == 2)
        #expect(result.pages[0].blocks.allSatisfy { $0.method == .embedded }, "\(result.pages[0].blocks)")
    }

    @Test func readingCopyOrdersUnruledRowsAndFlagsUncertainty() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "plain.pdf")
        let rows = [["Balance", "EUR 30"], ["Total", "EUR 120"], ["Paid", "EUR 90"]]
        try invoicePDF(rows, ruled: false).write(to: url)
        let result = try await PDFReading.read(url, engine: .vision)
        let page = try #require(result.pages.first)
        #expect(page.blocks.allSatisfy { $0.method == .vision })
        #expect(!page.warnings.isEmpty)
        for row in rows {
            #expect(page.blocks.contains { $0.text == row.joined(separator: " ") || $0.rows.contains(row) })
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SJEL_TEST_XBERG"] == "1"))
    func readingCopyChecksXbergBodyNotOnlyExitStatus() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "comparison.pdf")
        let rows = [["Total", "EUR 120"], ["Paid", "EUR 90"], ["Balance", ""]]
        try invoicePDF(rows, ruled: true).write(to: url)
        let result = try await PDFReading.read(url, engine: .xbergEnglish)
        #expect(result.markdown.contains("EUR 120"))
        #expect(result.markdown.contains("EUR 90"))
        #expect(!result.markdown.contains("EUR 30"))
        #expect(result.pages.first?.blocks.first?.method == .xberg)
    }

    @Test func readingCopyEscapesCellDelimitersAndMarkup() {
        let block = PDFReading.Block(kind: .table, method: .vision, bounds: nil,
                                     rows: [["Header", "Value"], ["A|B", "line\nbreak"], ["<img>"]])
        let doc = PDFReading(source: URL(fileURLWithPath: "/tmp/example.pdf"), sha256: "synthetic",
                             pages: [.init(number: 7, blocks: [block])])
        #expect(doc.markdown.contains("| A\\|B | line break |"))
        #expect(doc.markdown.contains("| &lt;img&gt; |  |"))
        #expect(doc.markdown.contains("#page=7"))
    }

    @Test func readingCopyRejectsUnsafeInputs() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "input.pdf")
        try digitallyBorn(["Test"]).write(to: url)
        try Data("not PDF".utf8).write(to: root.appending(path: "bad.pdf"))
        let link = root.appending(path: "alias.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        let hidden = root.appending(path: "nested/_Credentials/input.pdf")
        try FileManager.default.createDirectory(at: hidden.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: hidden)
        let dirLink = root.appending(path: "linked")
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: root)
        for file in [link, dirLink.appending(path: "input.pdf"), hidden, root.appending(path: "bad.pdf")] {
            await #expect(throws: Error.self) { try await PDFReading.read(file) }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SJEL_TEST_INVOICE_TABLES"] == "1"))
    func invoiceTableComparison() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.recognitionLanguages = ["de-DE", "en-US"].map { Locale.Language(identifier: $0) }
        for ruled in [false, true] {
            for (variant, rows) in [
                ("original", [["Total", "EUR 120"], ["Paid", "EUR 90"], ["Balance", "EUR 30"]]),
                ("reordered", [["Balance", "EUR 30"], ["Total", "EUR 120"], ["Paid", "EUR 90"]]),
                ("missing", [["Total", "EUR 120"], ["Paid", "EUR 90"], ["Balance", ""]]),
            ] {
                let name = (ruled ? "grid-" : "plain-") + variant
                let url = root.appending(path: name + ".pdf")
                let bytes = try invoicePDF(rows, ruled: ruled)
                try bytes.write(to: url)
                let intake = try await PDFIntake.open(url)
                let baseline = try #require(intake.pages.first)
                let document = try #require(PDFDocument(data: bytes))
                let image = try withExtendedLifetime(document) {
                    let page = try #require(document.page(at: 0))
                    #expect(page.string?.trimmingCharacters(in: .whitespacesAndNewlines) == "Page 1")
                    return try #require(page.thumbnail(of: CGSize(width: 1800, height: 1800), for: .cropBox)
                        .cgImage(forProposedRect: nil, context: nil, hints: nil))
                }
                let observations = try await request.perform(on: image)
                let lines = observations.flatMap { $0.document.text.lines.map(\.transcript) }
                let cells = observations.flatMap { $0.document.tables }.flatMap { table in
                    table.rows.map { row in
                        row.map { $0.content.text.lines.map(\.transcript).joined(separator: " ") }
                    }
                }
                print(name, "intake:", baseline.text, "vision:", lines, "rows:", cells)
                for field in rows.joined() where !field.isEmpty {
                    #expect(lines.contains(field), "Missing \(field) in \(name)")
                }
                if ruled {
                    #expect(cells == [["Item", "Amount"]] + rows, "Wrong table in \(name)")
                }
                if variant == "missing" {
                    #expect(!lines.joined().contains("30"))
                    #expect(!cells.joined().contains(where: { $0.contains("30") }))
                }
                if let folder = ProcessInfo.processInfo.environment["SJEL_INVOICE_FIXTURES"] {
                    let output = URL(fileURLWithPath: folder).appending(path: url.lastPathComponent)
                    try bytes.write(to: output, options: .withoutOverwriting)
                    let dense = URL(fileURLWithPath: folder).appending(path: "dense", directoryHint: .isDirectory)
                    try FileManager.default.createDirectory(at: dense, withIntermediateDirectories: true)
                    let items = (1...12).map { ["Invoice item \($0)", "EUR 10"] }
                    try invoicePDF(items + rows, ruled: ruled).write(
                        to: dense.appending(path: url.lastPathComponent), options: .withoutOverwriting)
                }
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SJEL_TEST_OCR_EXPORT"] == "1"))
    func searchableGermanExportWorksOutsidePDFKit() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "German scan.pdf")
        let doc = PDFDocument()
        doc.insert(try textPage(["Original searchable text"]), at: 0)
        doc.insert(try bitmapPage(["Rechnung Nr. 42", "Gesamtbetrag und Überweisung"]), at: 1)
        #expect(doc.write(to: source))
        let packet = try await PDFIntake.open(source)
        let output = try packet.export(cuts: [], to: root, addingOCR: true)
        let part = try #require(readReceipt(output).parts.first)
        #expect(part.pagesWithoutVerifiedText.isEmpty)

        let prepared = root.appending(path: "Workbench copy.pdf")
        try PDFIntake.searchableCopy(of: Data(contentsOf: source)).write(to: prepared)
        let alreadySearchable = try digitallyBorn(["Existing text"])
        #expect(try PDFIntake.searchableCopy(of: alreadySearchable) == alreadySearchable)
        for file in [output.appending(path: part.file), prepared] {
            let tool = Process()
            tool.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            tool.arguments = ["pdftotext", file.path, "-"]
            let stdout = Pipe()
            tool.standardOutput = stdout
            try tool.run()
            let text = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            tool.waitUntilExit()
            #expect(tool.terminationStatus == 0)
            #expect(text.contains("Original searchable text"))
            #expect(text.contains("Rechnung"))
            #expect(text.contains("Überweisung"))
        }
    }
}

private func scratch() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "sjel-test-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

private func readReceipt(_ folder: URL) throws -> PDFIntake.Receipt {
    try JSONDecoder().decode(PDFIntake.Receipt.self, from: Data(contentsOf: folder.appending(path: "source-pages.json")))
}

private func digitallyBorn(_ lines: [String], body: CGImage? = nil, footer: Bool = false,
                           overlay: (CGContext) -> Void = { _ in }) throws -> Data {
    let bytes = NSMutableData()
    var bounds = CGRect(x: 0, y: 0, width: 720, height: 480)
    let consumer = try #require(CGDataConsumer(data: bytes))
    let pdf = try #require(CGContext(consumer: consumer, mediaBox: &bounds, nil))
    pdf.beginPDFPage(nil)
    if let body { pdf.draw(body, in: CGRect(x: 0, y: 60, width: 720, height: 420)) }
    let top = footer ? 20 : 375
    for (index, line) in lines.enumerated() {
        let font = CTFontCreateWithName("Helvetica" as CFString, 28, nil)
        let text = NSAttributedString(string: line, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        pdf.textPosition = CGPoint(x: 60, y: top - index * 60)
        CTLineDraw(CTLineCreateWithAttributedString(text), pdf)
    }
    overlay(pdf)
    pdf.endPDFPage()
    pdf.closePDF()
    return bytes as Data
}

// Optional hidden text simulates a stale OCR layer over a scanned invoice.
private func invoicePDF(_ rows: [[String]], ruled: Bool, embeddedAmounts: [String] = []) throws -> Data {
    let bitmap = try #require(CGContext(data: nil, width: 1440, height: 840, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    bitmap.scaleBy(x: 2, y: 2)
    bitmap.setFillColor(gray: 1, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: 720, height: 420))
    bitmap.setFillColor(gray: 0, alpha: 1)
    let table = [["Item", "Amount"]] + rows
    let height = min(70, 320 / table.count)
    let font = CTFontCreateWithName("Helvetica" as CFString, min(24, CGFloat(height) / 2), nil)
    for (i, row) in table.enumerated() {
        for (j, label) in row.enumerated() {
            let box = CGRect(x: 80 + j * 280, y: 360 - (i + 1) * height, width: 280, height: height)
            if ruled { bitmap.stroke(box) }
            let text = NSAttributedString(string: label, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            bitmap.textPosition = CGPoint(x: box.minX + 16, y: box.minY + CGFloat(height) * 25 / 70)
            CTLineDraw(CTLineCreateWithAttributedString(text), bitmap)
        }
    }
    let body = try #require(bitmap.makeImage())
    return try digitallyBorn(["Page 1"], body: body, footer: true) { pdf in
        pdf.setTextDrawingMode(.invisible)
        for (i, label) in embeddedAmounts.enumerated() {
            let text = NSAttributedString(string: label, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let rowBottom = 60 + 360 - (i + 2) * height
            pdf.textPosition = CGPoint(x: 376, y: CGFloat(rowBottom) + CGFloat(height) * 25 / 70)
            CTLineDraw(CTLineCreateWithAttributedString(text), pdf)
        }
    }
}

private func textPage(_ lines: [String]) throws -> PDFPage {
    let content = try digitallyBorn(lines)
    let pdf = try #require(PDFDocument(data: content))
    return try #require(pdf.page(at: 0)?.copy() as? PDFPage)
}

private func bitmapPage(_ lines: [String]) throws -> PDFPage {
    let size = CGSize(width: 1080, height: 720)
    let image = NSImage(size: size, flipped: false) { rect in
        NSColor.white.setFill()
        rect.fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black]
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: CGPoint(x: 80, y: 560 - index * 160), withAttributes: attrs)
        }
        return true
    }
    let pixels = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    return try #require(PDFPage(image: NSImage(cgImage: pixels, size: size)))
}
