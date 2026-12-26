import Foundation

/// Applies user-approved export filenames to a freshly exported VaultIntake review folder
/// and keeps `source-pages.json` synchronized with the renamed PDF files.
enum DocumentExportNamer {
    struct Receipt: Codable, Equatable {
        let source: String
        let sha256: String
        var parts: [Part]

        struct Part: Codable, Equatable {
            var file: String
            let firstSourcePage: Int
            let lastSourcePage: Int
            let pagesWithoutVerifiedText: [Int]
        }
    }

    static func sanitizeFilename(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withoutExt = trimmed.lowercased().hasSuffix(".pdf")
            ? String(trimmed.dropLast(4))
            : trimmed
        let forbidden = CharacterSet(charactersIn: "/\\:#^[]|?*\"<>\r\n\t")
        let collapsed = withoutExt
            .components(separatedBy: forbidden)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let limited = String(collapsed.prefix(96)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !limited.isEmpty else { return nil }
        return "\(limited).pdf"
    }

    static func uniqueFilename(_ desired: String, existing: Set<String>) -> String {
        let lowerExisting = Set(existing.map { $0.lowercased() })
        guard lowerExisting.contains(desired.lowercased()) else { return desired }
        let stem = desired.lowercased().hasSuffix(".pdf") ? String(desired.dropLast(4)) : desired
        for suffix in 2...1000 {
            let candidate = "\(stem) \(suffix).pdf"
            if !lowerExisting.contains(candidate.lowercased()) {
                return candidate
            }
        }
        return "\(stem) \(UUID().uuidString.prefix(8)).pdf"
    }

    static func applyCustomNames(_ namesByRange: [ClosedRange<Int>: String], in reviewFolder: URL) throws {
        let sanitized = namesByRange.compactMapValues { sanitizeFilename($0) }
        guard !sanitized.isEmpty else { return }

        let receiptURL = reviewFolder.appending(path: "source-pages.json")
        let receiptData = try Data(contentsOf: receiptURL)
        var receipt = try JSONDecoder().decode(Receipt.self, from: receiptData)

        let fm = FileManager.default
        var usedNames = Set(receipt.parts.map(\.file))
        var changed = false

        for index in receipt.parts.indices {
            let part = receipt.parts[index]
            let range = part.firstSourcePage...part.lastSourcePage
            guard let desired = sanitized[range], desired != part.file else { continue }
            let sourceURL = reviewFolder.appending(path: part.file)
            guard fm.fileExists(atPath: sourceURL.path) else { continue }

            usedNames.remove(part.file)
            let finalName = uniqueFilename(desired, existing: usedNames)
            let destinationURL = reviewFolder.appending(path: finalName)
            try fm.moveItem(at: sourceURL, to: destinationURL)
            usedNames.insert(finalName)
            receipt.parts[index].file = finalName
            changed = true
        }

        if changed {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(receipt).write(to: receiptURL, options: .atomic)
        }
    }
}
