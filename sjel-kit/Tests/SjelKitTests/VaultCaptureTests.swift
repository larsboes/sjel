import Foundation
import Testing
@testable import SjelKit

@Suite struct VaultCaptureTests {
    static let date: Date = {
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute) = (2026, 12, 1, 8, 5)
        return Calendar(identifier: .gregorian).date(from: c)!
    }()

    static func vault(inbox: String? = "# Inbox\n\n## Quick capture\n\n- older\n\n## Later\n") throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "VaultCaptureTests-\(UUID().uuidString)")
        let inboxURL = root.appending(path: VaultCapture.inboxNote)
        try FileManager.default.createDirectory(at: inboxURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let inbox { try inbox.write(to: inboxURL, atomically: true, encoding: .utf8) }
        return root
    }

    @Test func bulletFlattensLinesAndRejectsEmptyText() {
        #expect(VaultCapture.bullet("  first\n\n second  ") == "- first second")
        #expect(VaultCapture.bullet("ran 5 km", time: Self.date) == "- 2026-12-01 08:05 ran 5 km")
        #expect(VaultCapture.bullet(" \n ") == nil)
    }

    @Test func monthNotePath() {
        #expect(VaultCapture.monthNote(for: Self.date) == "Journal/Monthly/2026-12.md")
    }

    @Test func renderFillsTheMonthlyTemplateTokens() {
        let template = "# {{date:MMMM YYYY}}\n{{title}} {{date}} {{unknown}}\n\n## Log\n"
        #expect(VaultCapture.render(template: template, title: "2026-12", date: Self.date)
            == "# December 2026\n2026-12 2026-12-01 {{unknown}}\n\n## Log\n")
    }

    @Test func fallbackMonthKeepsPropertiesAndLogSection() {
        let note = VaultCapture.fallbackMonth(for: Self.date)
        #expect(note.hasPrefix("---\ntype: journal\n"))
        #expect(note.contains("# December 2026\n"))
        #expect(note.contains("\n## Log\n"))
    }

    @Test func appendingGoesToTheEndOfTheSectionOrAddsIt() {
        let text = "# Inbox\n\n## Quick capture\n\n- older\n\n## Later\n- x\n"
        #expect(VaultCapture.appending("- new", section: "Quick capture", to: text)
            == "# Inbox\n\n## Quick capture\n\n- older\n- new\n\n## Later\n- x\n")
        #expect(VaultCapture.appending("- new", section: "Log", to: "# Note\n\n")
            == "# Note\n\n## Log\n\n- new\n")
    }

    @Test func captureWritesUnderQuickCapture() throws {
        let root = try Self.vault()
        defer { try? FileManager.default.removeItem(at: root) }
        try VaultCapture.captureToInbox("Check Mac intents", vaultRoot: root)
        let inbox = try String(contentsOf: root.appending(path: VaultCapture.inboxNote), encoding: .utf8)
        #expect(inbox == "# Inbox\n\n## Quick capture\n\n- older\n- Check Mac intents\n\n## Later\n")
        #expect(throws: VaultCapture.Failure.empty) { try VaultCapture.captureToInbox("  ", vaultRoot: root) }
    }

    @Test func captureRefusesAMissingInbox() throws {
        let root = try Self.vault(inbox: nil)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: VaultCapture.Failure.missingNote(VaultCapture.inboxNote)) {
            try VaultCapture.captureToInbox("x", vaultRoot: root)
        }
    }

    @Test func logCreatesTheMonthFromTheTemplateThenAppends() throws {
        let root = try Self.vault()
        defer { try? FileManager.default.removeItem(at: root) }
        let template = root.appending(path: VaultCapture.monthlyTemplate)
        try FileManager.default.createDirectory(at: template.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "---\ntype: journal\n---\n\n# {{date:MMMM YYYY}}\n\n## Log\n".write(to: template, atomically: true, encoding: .utf8)

        #expect(try VaultCapture.logToJournal("ran 5 km", at: Self.date, vaultRoot: root) == "2026-12")
        try VaultCapture.logToJournal("read", at: Self.date, vaultRoot: root)
        let note = try String(contentsOf: root.appending(path: VaultCapture.monthNote(for: Self.date)), encoding: .utf8)
        #expect(note == "---\ntype: journal\n---\n\n# December 2026\n\n## Log\n- 2026-12-01 08:05 ran 5 km\n- 2026-12-01 08:05 read\n")
    }
}
