import Foundation

/// Capture to Inbox and Log to Journal on the Mac and the iPhone.
/// Capture adds a bullet under `## Quick capture` in the vault Inbox. The Vault Contract's Inbox
/// section names it as the manual capture point (vault decision 2026-12-01). Log adds a line
/// with its day and time to `## Log` in this month's journal note and creates the note from
/// `Resources/Templates/Monthly.md` first, so it keeps its properties.
public enum VaultCapture {
    public static let inboxNote = "Inbox/Inbox.md"
    public static let inboxSection = "Quick capture"
    public static let logSection = "Log"
    public static let monthlyTemplate = "Resources/Templates/Monthly.md"

    public enum Failure: LocalizedError, Equatable {
        case empty
        case missingNote(String)
        case noteExists(String)

        public var errorDescription: String? {
            switch self {
            case .empty: "Nothing to save."
            case .missingNote(let note): "\(note) is missing."
            case .noteExists(let note): "\(note) already exists."
            }
        }
    }

    // MARK: Text rules

    public static func monthNote(for date: Date) -> String {
        "Journal/Monthly/\(yearMonth(date)).md"
    }

    /// One Markdown bullet, with the day because a note holds a whole month. `web/src/lib/journal/log.ts` reads this form. Line breaks inside the text become spaces so the bullet stays one item.
    public static func bullet(_ text: String, time: Date? = nil) -> String? {
        let flat = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !flat.isEmpty else { return nil }
        if let time { return "- \(format("yyyy-MM-dd HH:mm", time)) \(flat)" }
        return "- \(flat)"
    }

    /// `text` with `line` added at the end of its `## <section>`, or with the section added at the end.
    public static func appending(_ line: String, section: String, to text: String) -> String {
        var text = text
        if let range = text.range(of: "\n## \(section)\n") {
            let rest = text[range.upperBound...]
            let end = rest.range(of: "\n## ")?.lowerBound ?? text.endIndex
            var existing = String(text[range.upperBound..<end])
            while existing.hasSuffix("\n") { existing.removeLast() }
            text.replaceSubrange(range.upperBound..<end, with: (existing.isEmpty ? "" : existing + "\n") + line + "\n")
        } else {
            while text.hasSuffix("\n") { text.removeLast() }
            text += "\n\n## \(section)\n\n" + line + "\n"
        }
        return text
    }

    /// Render the Obsidian core Templates tokens that the Monthly template uses:
    /// `{{title}}`, `{{date}}` and `{{date:FORMAT}}` with Moment.js tokens
    /// (https://help.obsidian.md/plugins/templates). Unknown tokens stay as written.
    public static func render(template: String, title: String, date: Date) -> String {
        var out = template.replacingOccurrences(of: "{{title}}", with: title)
        out = out.replacingOccurrences(of: "{{date}}", with: format("yyyy-MM-dd", date))
        while let open = out.range(of: "{{date:"),
              let close = out.range(of: "}}", range: open.upperBound..<out.endIndex) {
            let moment = String(out[open.upperBound..<close.lowerBound])
            out.replaceSubrange(open.lowerBound..<close.upperBound,
                                with: format(unicodePattern(fromMoment: moment), date, locale: "en_US"))
        }
        return out
    }

    /// Moment.js year and day tokens differ from Unicode date patterns; month and time tokens match.
    static func unicodePattern(fromMoment moment: String) -> String {
        moment.replacingOccurrences(of: "YYYY", with: "yyyy")
            .replacingOccurrences(of: "dddd", with: "EEEE")
            .replacingOccurrences(of: "ddd", with: "EEE")
            .replacingOccurrences(of: "DD", with: "dd")
            .replacingOccurrences(of: "Do", with: "d")
    }

    /// Used when the vault has no Monthly template. Matches the template's properties.
    public static func fallbackMonth(for date: Date) -> String {
        render(template: """
        ---
        type: journal
        summary: ""
        categories:
          - "[[Journal/Journal|Journal]]"
        ---

        # {{date:MMMM YYYY}}

        ## Log

        """, title: yearMonth(date), date: date)
    }

    // MARK: Vault writes

    /// Adds `text` under Quick capture. The Inbox note must exist.
    public static func captureToInbox(_ text: String, vaultRoot: URL) throws {
        guard let line = bullet(text) else { throw Failure.empty }
        let url = vaultRoot.appending(path: inboxNote)
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.missingNote(inboxNote) }
        try append(line, section: inboxSection, at: url)
    }

    /// Adds a timed line to this month's Log. Returns the month, for example `2026-12`.
    @discardableResult
    public static func logToJournal(_ text: String, at date: Date = .now, vaultRoot: URL) throws -> String {
        guard let line = bullet(text, time: date) else { throw Failure.empty }
        let note = monthNote(for: date)
        let url = vaultRoot.appending(path: note)
        let title = yearMonth(date)
        if !FileManager.default.fileExists(atPath: url.path) {
            let template = try? String(contentsOf: vaultRoot.appending(path: monthlyTemplate), encoding: .utf8)
            let body = template.map { render(template: $0, title: title, date: date) } ?? fallbackMonth(for: date)
            try create(note, text: body, at: url)
        }
        try append(line, section: logSection, at: url)
        return title
    }

    /// Writes through `NSFileCoordinator`, so iCloud Drive and Obsidian see one consistent file.
    private static func coordinated(_ url: URL, _ body: (URL) throws -> Void) throws {
        var coordError: NSError?
        var bodyError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { target in
            do { try body(target) } catch { bodyError = error }
        }
        if let error = coordError ?? bodyError { throw error }
    }

    private static func append(_ line: String, section: String, at url: URL) throws {
        try coordinated(url) { target in
            let text = try String(contentsOf: target, encoding: .utf8)
            try appending(line, section: section, to: text).write(to: target, atomically: true, encoding: .utf8)
        }
    }

    private static func create(_ note: String, text: String, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try coordinated(url) { target in
            guard !FileManager.default.fileExists(atPath: target.path) else { throw Failure.noteExists(note) }
            try text.write(to: target, atomically: true, encoding: .utf8)
        }
    }

    private static func yearMonth(_ date: Date) -> String { format("yyyy-MM", date) }

    private static func format(_ pattern: String, _ date: Date, locale: String = "en_US_POSIX") -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: locale)
        f.dateFormat = pattern
        return f.string(from: date)
    }
}
