import Foundation

struct VaultReferenceNoteInput: Equatable, Sendable {
    let title: String
    let summary: String
    let tags: [String]
    let ocrText: String
    let capturedAt: Date?
    let assetKind: String

    init(
        title: String,
        summary: String,
        tags: [String],
        ocrText: String,
        capturedAt: Date? = nil,
        assetKind: String = "Photo"
    ) {
        self.title = title
        self.summary = summary
        self.tags = tags
        self.ocrText = ocrText
        self.capturedAt = capturedAt
        self.assetKind = assetKind
    }
}

struct VaultReferenceNoteReceipt: Equatable, Sendable {
    let url: URL
    let relativePath: String
    let filename: String
}

/// Pure-Swift formatter and non-overwriting writer for OCR reference notes in `$VAULT/Resources/Inbox/`.
enum VaultReferenceNote {
    static let inboxRelativeFolder = "Resources/Inbox"

    static func sanitizeFilename(_ raw: String, fallback: String = "Extracted Reference") -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:#^[]|?*\"<>\r\n\t")
        let collapsed = raw
            .components(separatedBy: forbidden)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let limited = String(collapsed.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return limited.isEmpty ? fallback : limited
    }

    static func dayStamp(from date: Date = .now, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func parseTags(_ raw: String) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for token in raw.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace }) {
            let cleaned = String(token)
                .lowercased()
                .replacingOccurrences(of: "#", with: "")
                .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-")).inverted)
                .joined()
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { continue }
            result.append(cleaned)
        }
        return result
    }

    static func yamlQuoted(_ raw: String) -> String {
        let singleLine = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let escaped = singleLine
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    static func proposedFilename(title: String, date: Date = .now, timeZone: TimeZone = .current) -> String {
        let day = dayStamp(from: date, timeZone: timeZone)
        let safeTitle = sanitizeFilename(title)
        return "\(day) \(safeTitle).md"
    }

    static func formatMarkdown(_ input: VaultReferenceNoteInput, createdAt: Date = .now) -> String {
        let cleanTitle = sanitizeFilename(input.title)
        let cleanSummary = input.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanOCR = input.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTags = parseTags(input.tags.joined(separator: ", "))

        var frontmatter: [String] = [
            "---",
            "type: \"note\"",
            "source: \"sjel-photos\"",
            "media: \(yamlQuoted(input.assetKind))",
            "created: \(yamlQuoted(createdAt.ISO8601Format()))"
        ]
        if let capturedAt = input.capturedAt {
            frontmatter.append("captured: \(yamlQuoted(capturedAt.ISO8601Format()))")
        }
        if !cleanSummary.isEmpty {
            frontmatter.append("summary: \(yamlQuoted(cleanSummary))")
        }
        if !cleanTags.isEmpty {
            frontmatter.append("tags:")
            for tag in cleanTags {
                frontmatter.append("  - \(tag)")
            }
        }
        frontmatter.append("---")

        var sections: [String] = [frontmatter.joined(separator: "\n"), "# \(cleanTitle)"]
        if !cleanSummary.isEmpty {
            sections.append("## Summary\n\n\(cleanSummary)")
        }
        if !cleanOCR.isEmpty {
            sections.append("## Extracted Text\n\n\(cleanOCR)")
        }
        return sections.joined(separator: "\n\n") + "\n"
    }

    static func write(
        _ input: VaultReferenceNoteInput,
        vaultRoot: URL,
        createdAt: Date = .now,
        timeZone: TimeZone = .current
    ) throws -> VaultReferenceNoteReceipt {
        let inboxURL = vaultRoot.appending(path: inboxRelativeFolder, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inboxURL, withIntermediateDirectories: true)

        let baseStem = "\(dayStamp(from: createdAt, timeZone: timeZone)) \(sanitizeFilename(input.title))"
        let markdown = formatMarkdown(input, createdAt: createdAt)
        let data = Data(markdown.utf8)

        for attempt in 1...1000 {
            let filename = attempt == 1 ? "\(baseStem).md" : "\(baseStem) \(attempt).md"
            let candidateURL = inboxURL.appending(path: filename)
            do {
                try data.write(to: candidateURL, options: .withoutOverwriting)
                return VaultReferenceNoteReceipt(
                    url: candidateURL,
                    relativePath: "\(inboxRelativeFolder)/\(filename)",
                    filename: filename
                )
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}

/// Pure-Swift representation of structured OCR output (mapped from Vision's `DocumentObservation`).
struct StructuredDocumentContent: Equatable, Sendable {
    struct ListItem: Equatable, Sendable {
        let marker: String?
        let isOrdered: Bool
        let text: String

        init(marker: String? = nil, isOrdered: Bool = false, text: String) {
            self.marker = marker
            self.isOrdered = isOrdered
            self.text = text
        }
    }

    struct List: Equatable, Sendable {
        let items: [ListItem]
    }

    struct Table: Equatable, Sendable {
        let rows: [[String]]
    }

    struct Barcode: Equatable, Sendable {
        let symbology: String?
        let payload: String

        init(symbology: String? = nil, payload: String) {
            self.symbology = symbology
            self.payload = payload
        }
    }

    enum Block: Equatable, Sendable {
        case heading(String)
        case paragraph(String)
        case list(List)
        case table(Table)
    }

    var title: String?
    var blocks: [Block]
    var detectedURLs: [String]
    var barcodes: [Barcode]
    var fallbackPlainText: String

    init(
        title: String? = nil,
        blocks: [Block] = [],
        detectedURLs: [String] = [],
        barcodes: [Barcode] = [],
        fallbackPlainText: String = ""
    ) {
        self.title = title
        self.blocks = blocks
        self.detectedURLs = detectedURLs
        self.barcodes = barcodes
        self.fallbackPlainText = fallbackPlainText
    }
}

