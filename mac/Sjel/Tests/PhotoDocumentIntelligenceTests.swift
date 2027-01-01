import Foundation
import Testing
@testable import Sjel

enum PhotoDocumentIntelligenceTests {
    @Test static func main() async throws {
        try testReferenceNoteFallback()
        try testDocumentFilingFallback()
        try testVaultReferenceNoteFormattingAndNonOverwrite()
        try testDocumentExportNamer()
        try testPhotoImportPlanValidation()
        try await testAssistantAndDailyBrief()
        print("Passed photo/document intelligence, local assistant, vault reference note, export namer, and photo import plan tests.")
    }

    private static func testReferenceNoteFallback() throws {
        let sampleOCR = """
        9:41
        5G 100%
        Guest Wi-Fi Credentials
        Network: Studio-5G
        Password: correct-horse-battery
        """
        let draft = MacOnDeviceIntelligence.fallbackReferenceNote(from: sampleOCR)
        #expect(draft.title == "Guest Wi-Fi Credentials", "Unexpected title: \(draft.title)")
        #expect(draft.summary.contains("Guest Wi-Fi Credentials"), "Summary should mention first line")
        #expect(draft.tags.contains("wifi"), "Expected wifi tag, got \(draft.tags)")
        #expect(draft.tags.contains("reference"), "Expected reference tag, got \(draft.tags)")
        #expect(!draft.usedFoundationModel)

        let emptyDraft = MacOnDeviceIntelligence.fallbackReferenceNote(from: "   \n  ")
        #expect(emptyDraft.title == "Extracted Reference")
        #expect(emptyDraft.tags == ["reference"])
    }

    private static func testDocumentFilingFallback() throws {
        let invoiceOCR = """
        Beispiel Mobilfunk GmbH
        Kundennummer: 123456789
        Datum: 14.03.2026
        Rechnung für Mobilfunk Tarif Basis
        Gesamtbetrag inkl. MwSt: 39,95 EUR
        IBAN: DE89370400440532013000
        """
        let suggestion = MacOnDeviceIntelligence.fallbackDocumentFiling(
            from: invoiceOCR,
            currentFilename: "Scan_0042.pdf"
        )
        #expect(suggestion.date == "2026-03-14", "Expected 2026-03-14, got \(suggestion.date)")
        #expect(suggestion.counterparty == "Beispiel Mobilfunk GmbH", "Unexpected counterparty: \(suggestion.counterparty)")
        #expect(suggestion.suggestedFilename.hasPrefix("2026-03-14 Beispiel Mobilfunk GmbH"), "Unexpected filename: \(suggestion.suggestedFilename)")
        #expect(suggestion.suggestedFilename.hasSuffix(".pdf"))
        #expect(
            suggestion.targetFolder == "~/Documents/Finance" || suggestion.targetFolder == "~/Documents/Contracts",
            "Unexpected folder: \(suggestion.targetFolder)"
        )

        let germanNamedDate = MacOnDeviceIntelligence.extractFirstDate(from: "Ausgestellt am 7. März 2025 in Hamburg")
        #expect(germanNamedDate == "2025-03-07", "Got \(String(describing: germanNamedDate))")

        let englishNamedDate = MacOnDeviceIntelligence.extractFirstDate(from: "Issued March 2, 2024")
        #expect(englishNamedDate == "2024-03-02", "Got \(String(describing: englishNamedDate))")

        let healthSuggestion = MacOnDeviceIntelligence.fallbackDocumentFiling(
            from: "Arztpraxis Dr. Weber\nBefund vom 2026-05-01\nDiagnose und Laborwerte für Patient",
            currentFilename: "doc.pdf"
        )
        #expect(healthSuggestion.date == "2026-05-01")
        #expect(healthSuggestion.targetFolder == "~/Documents/Health", "Got \(healthSuggestion.targetFolder)")

        let payslip = MacOnDeviceIntelligence.fallbackDocumentFiling(
            from: "Beispiel GmbH\nEntgeltabrechnung Mai 2026\nLohnsteuer, Versicherung, IBAN", currentFilename: "doc.pdf"
        )
        #expect(payslip.targetFolder == "Areas/Work", "Got \(payslip.targetFolder)")

        for (raw, folder) in [
            "~/Documents/Health/2026": "~/Documents/Health", "Areas/Finance": "~/Documents/Finance", "travel": "~/Documents/Travel",
            "Areas/Work": "Areas/Work", "Identity": "Identity",
        ] {
            #expect(MacOnDeviceIntelligence.normalizeDocumentFolder(raw) == folder)
        }
        #expect(MacOnDeviceIntelligence.normalizeDocumentFolder("Elsewhere") == nil)
    }

    private static func testVaultReferenceNoteFormattingAndNonOverwrite() throws {
        let vaultRoot = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appending(path: "sjel-ref-note-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: vaultRoot) }

        let fixedDate = Date(timeIntervalSince1970: 1_775_000_000) // 2026-03-31 UTC
        let utc = TimeZone(secondsFromGMT: 0)!
        let input = VaultReferenceNoteInput(
            title: "Book: \"Deep Work\" / Notes?",
            summary: "Key takeaway on \"focus\" blocks.\nLine two.",
            tags: ["#Reading", "Reference", "reading", "deep-work"],
            ocrText: "Schedule every minute of your workday.",
            capturedAt: fixedDate.addingTimeInterval(-3600),
            assetKind: "Screenshot"
        )

        let markdown = VaultReferenceNote.formatMarkdown(input, createdAt: fixedDate)
        #expect(markdown.hasPrefix("---\ntype: \"note\"\nsource: \"sjel-photos\"\nmedia: \"Screenshot\"\n"))
        #expect(markdown.contains("summary: \"Key takeaway on \\\"focus\\\" blocks. Line two.\""))
        #expect(markdown.contains("tags:\n  - reading\n  - reference\n  - deep-work\n"))
        #expect(markdown.contains("## Summary\n\nKey takeaway on \"focus\" blocks.\nLine two."))
        #expect(markdown.contains("## Extracted Text\n\nSchedule every minute of your workday."))

        let first = try VaultReferenceNote.write(input, vaultRoot: vaultRoot, createdAt: fixedDate, timeZone: utc)
        let second = try VaultReferenceNote.write(input, vaultRoot: vaultRoot, createdAt: fixedDate, timeZone: utc)
        let third = try VaultReferenceNote.write(input, vaultRoot: vaultRoot, createdAt: fixedDate, timeZone: utc)

        #expect(first.relativePath == "Inbox/2026-03-31 Book Deep Work Notes.md", "Got \(first.relativePath)")
        #expect(second.relativePath == "Inbox/2026-03-31 Book Deep Work Notes 2.md", "Got \(second.relativePath)")
        #expect(third.relativePath == "Inbox/2026-03-31 Book Deep Work Notes 3.md", "Got \(third.relativePath)")

        let savedFirst = try String(contentsOf: first.url, encoding: .utf8)
        #expect(savedFirst == markdown)
        #expect(FileManager.default.fileExists(atPath: second.url.path))
        #expect(FileManager.default.fileExists(atPath: third.url.path))
    }

    private static func testDocumentExportNamer() throws {
        let folder = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appending(path: "sjel-export-namer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let pdf1 = folder.appending(path: "Pages 1–2.pdf")
        let pdf2 = folder.appending(path: "Pages 3–3.pdf")
        try Data("pdf-one".utf8).write(to: pdf1)
        try Data("pdf-two".utf8).write(to: pdf2)

        let receipt = DocumentExportNamer.Receipt(
            source: "Scan.pdf",
            sha256: "deadbeef",
            parts: [
                .init(file: "Pages 1–2.pdf", firstSourcePage: 1, lastSourcePage: 2, pagesWithoutVerifiedText: []),
                .init(file: "Pages 3–3.pdf", firstSourcePage: 3, lastSourcePage: 3, pagesWithoutVerifiedText: [])
            ]
        )
        let receiptURL = folder.appending(path: "source-pages.json")
        try JSONEncoder().encode(receipt).write(to: receiptURL)

        // Apply the same desired filename to both ranges to test collision deduplication.
        try DocumentExportNamer.applyCustomNames([
            1...2: "2026-03-14 Beispiel / Rechnung",
            3...3: "2026-03-14 Beispiel / Rechnung.pdf"
        ], in: folder)

        let updated = try JSONDecoder().decode(DocumentExportNamer.Receipt.self, from: Data(contentsOf: receiptURL))
        #expect(updated.parts[0].file == "2026-03-14 Beispiel Rechnung.pdf", "Got \(updated.parts[0].file)")
        #expect(updated.parts[1].file == "2026-03-14 Beispiel Rechnung 2.pdf", "Got \(updated.parts[1].file)")
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: updated.parts[0].file).path))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: updated.parts[1].file).path))
        #expect(!FileManager.default.fileExists(atPath: pdf1.path))
    }

    private static func testPhotoImportPlanValidation() throws {
        let a = PhotoImportItem(
            url: URL(filePath: "/tmp/clip1.mov"),
            isVideo: true,
            creationDate: Date(timeIntervalSince1970: 1_700_000_000),
            latitude: 53.5511,
            longitude: 9.9937
        )
        let b = PhotoImportItem(
            url: URL(filePath: "/tmp/still1.jpg"),
            isVideo: false,
            creationDate: nil,
            latitude: nil,
            longitude: nil
        )
        let plan = try PhotoImportPlan(items: [a, b], albumTitle: "  Summer Trip  ")
        #expect(plan.albumTitle == "Summer Trip")
        #expect(plan.videoCount == 1 && plan.photoCount == 1)
        #expect(plan.datedCount == 1 && plan.geotaggedCount == 1)

        let blankAlbumPlan = try PhotoImportPlan(items: [a], albumTitle: "   ")
        #expect(blankAlbumPlan.albumTitle == nil)

        expectImportError(.emptySelection) { _ = try PhotoImportPlan(items: []) }
        expectImportError(.duplicateURL("clip1.mov")) { _ = try PhotoImportPlan(items: [a, a]) }
        expectImportError(.invalidAlbumTitle) { _ = try PhotoImportPlan(items: [a], albumTitle: "Line1\nLine2") }
        let webItem = PhotoImportItem(url: URL(string: "https://example.com/photo.jpg")!, isVideo: false)
        expectImportError(.invalidFileURL("https://example.com/photo.jpg")) { _ = try PhotoImportPlan(items: [webItem]) }
    }

    private static func testAssistantAndDailyBrief() async throws {
        #expect(MacOnDeviceIntelligence.looksLikeQuestion("what security alerts do I have?"))
        #expect(MacOnDeviceIntelligence.looksLikeQuestion("next train to Berlin"))
        #expect(!MacOnDeviceIntelligence.looksLikeQuestion("hi"))

        let tempRoot = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appending(path: "sjel-intel-test-\(UUID().uuidString)")
        let vaultRoot = tempRoot.appending(path: "vault", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: vaultRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let secReply = await MacOnDeviceIntelligence.assistantReply(
            for: "any security alerts?",
            vaultRoot: vaultRoot,
            now: now
        )
        #expect(!secReply.usedFoundationModel)
        #expect(secReply.sources == ["Needs You"], "Unexpected sources: \(secReply.sources)")
        #expect(secReply.text.contains("Security"))
        let security = vaultRoot.appending(path: "Areas/Digital/Security")
        try FileManager.default.createDirectory(at: security, withIntermediateDirectories: true)
        let digest = security.appending(path: SecurityDigestSummary.fileName)
        try Data("{}".utf8).write(to: digest)
        let malformed = await MacOnDeviceIntelligence.dailyBrief(vaultRoot: vaultRoot)
        #expect(malformed.text.contains("full scan"))
        let timestamp = Int(Date.now.timeIntervalSince1970)
        // One snapshot: the projects part is added to the same decision file below.
        func snapshot(_ projects: String) -> Data {
            Data("""
            {"schema_version":2,"generation":"fixture","scan_errors":0,"status":"clean","actionable_count":0,"action_items":[],
             "scope_times":{"repos":\(timestamp),"apps":\(timestamp),"installed":\(timestamp),"posture":\(timestamp)}\(projects)}
            """.utf8)
        }
        try snapshot("").write(to: digest)
        let scan = security.appending(path: "scan.json")
        try Data(#"{"scanned":"today","generation":"fixture","errors":[]}"#.utf8).write(to: scan)
        let missing = await MacOnDeviceIntelligence.dailyBrief(vaultRoot: vaultRoot)
        #expect(missing.text.contains("refresh the project list"))
        try snapshot(#","groups":[],"projects":[]"#).write(to: digest)
        let clear = await MacOnDeviceIntelligence.dailyBrief(vaultRoot: vaultRoot)
        #expect(clear.text.contains("no pending decisions"))

        try snapshot("""
        ,"groups":[{"name":"Forks","project_count":2}],
        "projects":[{"name":"Sample","policy":"auto",
        "updates":[{"kind":"security","package":"Example","current":"1","latest":"2","auto_updatable":false,"route":"you","reason":"Raise it."}]}]
        """).write(to: digest)
        let projectReply = await MacOnDeviceIntelligence.assistantReply(
            for: "Projects with security updates?", vaultRoot: vaultRoot
        )
        #expect(!projectReply.usedFoundationModel)
        #expect(projectReply.text.contains("1 to review") && projectReply.text.contains("Sample"))
        #expect(projectReply.text.contains("Projects: 2. Forks (2)."), "\(projectReply.text)")
        let mixed = await MacOnDeviceIntelligence.assistantReply(
            for: "Security and flights?", vaultRoot: vaultRoot
        )
        #expect(!mixed.usedFoundationModel && mixed.sources == ["Needs You", "Upcoming Trips"])
        try Data(#"{"scanned":"today","generation":"different","errors":[]}"#.utf8).write(to: scan)
        let incomplete = await MacOnDeviceIntelligence.dailyBrief(vaultRoot: vaultRoot)
        #expect(incomplete.text.contains("versions differ") && !incomplete.text.contains("Example"))

        let tripReply = await MacOnDeviceIntelligence.assistantReply(
            for: "when is my next train?",
            vaultRoot: vaultRoot,
            now: now
        )
        #expect(tripReply.sources == ["Upcoming Trips"], "Unexpected sources: \(tripReply.sources)")

        let tripNotes = vaultRoot.appending(path: "Atlas/Events/Trips", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tripNotes, withIntermediateDirectories: true)
        try Data("""
        | Train | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |
        | --- | --- | --- | --- | --- | --- |
        | EX 47 | West Central | East Park | 2027-01-22T00:01:00+01:00 | | |
        """.utf8).write(to: tripNotes.appending(path: "Sample.md"))
        let brief = await MacOnDeviceIntelligence.dailyBrief(vaultRoot: vaultRoot, now: now)
        #expect(brief.text.contains("EX 47 (West Central → East Park)"))
        #expect(brief.text.contains("versions differ"))
        #expect(!brief.usedFoundationModel)
        #expect(brief.sources.contains("Needs You") && brief.sources.contains("Upcoming Trips"))
        #expect(!brief.text.isEmpty)
    }

    private static func expectImportError(_ expected: PhotoImportError, _ body: () throws -> Void) {
        do {
            try body()
            preconditionFailure("Expected \(expected)")
        } catch {
            #expect(error as? PhotoImportError == expected, "Unexpected error: \(error)")
        }
    }
}
