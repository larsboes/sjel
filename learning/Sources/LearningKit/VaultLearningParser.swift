import Foundation

/// Parses and formats Vocab, Affirmation, Quote, and Knowledge notes in an Obsidian vault.
public enum VaultLearningParser {
    public static func loadAll(root: URL) -> [LearningCard] {
        var cards: [LearningCard] = []

        let stdRoot = root.standardizedFileURL

        // 1. Vocab lists: Resources/Vocab.md and Resources/Vocab/*.md
        let vocabFile = stdRoot.appendingPathComponent("Resources/Vocab.md")
        if let text = try? String(contentsOf: vocabFile, encoding: .utf8) {
            cards.append(contentsOf: parseVocabList(text: text, relPath: "Resources/Vocab.md"))
        }
        let vocabDir = stdRoot.appendingPathComponent("Resources/Vocab", isDirectory: true)
        for file in sortedMarkdownFiles(under: vocabDir) {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let rel = relativePath(of: file, under: stdRoot)
            cards.append(contentsOf: parseVocabList(text: text, relPath: rel))
        }

        // 2. Affirmations & Quotes lists
        let listNotes: [(path: String, kind: LearningCard.Kind)] = [
            ("Resources/Affirmations.md", .affirmation),
            ("Journal/Affirmations.md", .affirmation),
            ("Resources/Quotes and one-liners.md", .quote),
            ("Resources/Quotes.md", .quote)
        ]
        for item in listNotes {
            let url = stdRoot.appendingPathComponent(item.path)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            cards.append(contentsOf: parseListNote(text: text, relPath: item.path, kind: item.kind))
        }

        // 3. Knowledge/ concepts, claims, learnings, and individual vocab/affirmation notes
        let knowledgeDir = stdRoot.appendingPathComponent("Knowledge", isDirectory: true)
        for file in sortedMarkdownFiles(under: knowledgeDir) {
            let fileName = file.deletingPathExtension().lastPathComponent
            if fileName == "Knowledge" || fileName == "Learning Log" { continue }
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            if let card = parseKnowledgeNote(text: text, file: file, root: stdRoot) {
                cards.append(card)
            }
        }

        return cards
    }

    public static func formatEntryBlock(
        kind: LearningCard.Kind,
        title: String,
        snippet: String,
        example: String,
        tag: String
    ) -> String {
        switch kind {
        case .vocab:
            var line = "- **\(title.isEmpty ? "Word" : title)** — \(snippet)"
            if !example.isEmpty { line += " · *\(example)*" }
            if !tag.isEmpty { line += " [\(tag)]" }
            return line
        case .quote:
            var lines = ["> \(snippet)"]
            if !title.isEmpty {
                lines.append("")
                lines.append("— \(title)")
            }
            return lines.joined(separator: "\n")
        default:
            return "- \(snippet)"
        }
    }

    public static func formatNewNote(
        kind: LearningCard.Kind,
        entryBlock: String
    ) -> String {
        let (heading, summary): (String, String) = switch kind {
        case .vocab: ("Vocab", "Vocabulary words and phrases for active review.")
        case .quote: ("Quotes", "Saved quotations and one-liners.")
        default: ("Affirmations", "Personal affirmations and reminders.")
        }
        return """
        ---
        type: reference
        summary: "\(summary)"
        categories:
          - "[[Resources/Resources|Resources]]"
        ---

        # \(heading)

        \(entryBlock)
        """
    }

    private static func parseVocabList(text: String, relPath: String) -> [LearningCard] {
        let lines = text.components(separatedBy: .newlines)
        let bodyStart = frontmatterEndIndex(in: lines)
        var currentSection: String?
        var cards: [LearningCard] = []
        var seenKeys: [String: Int] = [:]

        for raw in lines.dropFirst(bodyStart) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("## ") {
                currentSection = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }

            if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") {
                let cols = trimmed
                    .dropFirst()
                    .dropLast()
                    .components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if cols.count >= 2 {
                    let word = stripBold(cols[0])
                    let meaning = cols[1]
                    let isHeaderOrDivider = word.lowercased() == "word"
                        || word.lowercased() == "term"
                        || word.allSatisfy { $0 == "-" || $0 == ":" }
                    if !isHeaderOrDivider, !word.isEmpty, !meaning.isEmpty {
                        let example = cols.count >= 3 && !cols[2].isEmpty ? stripItalics(cols[2]) : nil
                        cards.append(LearningCard(
                            id: stableID(relPath: relPath, key: word, seen: &seenKeys),
                            title: word,
                            kind: .vocab,
                            snippet: meaning,
                            example: example,
                            tag: currentSection,
                            sourcePath: relPath
                        ))
                    }
                }
                continue
            }

            guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") else { continue }
            var body = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)

            var inlineTag = currentSection
            if body.hasSuffix("]"), let open = body.lastIndex(of: "[") {
                let candidate = String(body[body.index(after: open)..<body.index(before: body.endIndex)])
                    .trimmingCharacters(in: .whitespaces)
                if !candidate.isEmpty && !candidate.contains("[") {
                    inlineTag = candidate
                    body = String(body[..<open]).trimmingCharacters(in: .whitespaces)
                }
            }

            let separators = [" — ", " – ", " :: ", ": ", " - "]
            var term = ""
            var rest = ""
            for sep in separators {
                if let range = body.range(of: sep) {
                    term = stripBold(String(body[..<range.lowerBound]))
                    rest = String(body[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    break
                }
            }
            guard !term.isEmpty, !rest.isEmpty else { continue }

            var meaning = rest
            var example: String?
            if let exRange = rest.range(of: " · ") {
                meaning = String(rest[..<exRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let exRaw = String(rest[exRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                example = stripItalics(exRaw)
            }

            cards.append(LearningCard(
                id: stableID(relPath: relPath, key: term, seen: &seenKeys),
                title: term,
                kind: .vocab,
                snippet: meaning,
                example: example,
                tag: inlineTag,
                sourcePath: relPath
            ))
        }

        return cards
    }

    private static func parseListNote(text: String, relPath: String, kind: LearningCard.Kind) -> [LearningCard] {
        let lines = text.components(separatedBy: .newlines)
        let bodyLines = Array(lines.dropFirst(frontmatterEndIndex(in: lines)))
        var currentSection: String?
        var cards: [LearningCard] = []
        var seenKeys: [String: Int] = [:]

        var index = 0
        while index < bodyLines.count {
            let trimmed = bodyLines[index].trimmingCharacters(in: .whitespaces)
            index += 1
            if trimmed.hasPrefix("## ") {
                currentSection = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("> ") else { continue }
            let clean = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            guard clean.count > 8 else { continue }

            var attribution: String?
            if kind == .quote && trimmed.hasPrefix("> ") {
                var lookahead = index
                while lookahead < bodyLines.count && bodyLines[lookahead].trimmingCharacters(in: .whitespaces).isEmpty {
                    lookahead += 1
                }
                if lookahead < bodyLines.count {
                    let nextTrimmed = bodyLines[lookahead].trimmingCharacters(in: .whitespaces)
                    for prefix in ["— ", "– ", "-- "] {
                        if nextTrimmed.hasPrefix(prefix) {
                            let author = String(nextTrimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                            if !author.isEmpty {
                                attribution = author
                                index = lookahead + 1
                            }
                            break
                        }
                    }
                }
            }

            let defaultTitle = kind == .quote ? "Saved Quote" : "Personal Affirmation"
            cards.append(LearningCard(
                id: stableID(relPath: relPath, key: clean, seen: &seenKeys),
                title: attribution ?? currentSection ?? defaultTitle,
                kind: kind,
                snippet: clean,
                tag: currentSection,
                sourcePath: relPath
            ))
        }
        return cards
    }

    private static func parseKnowledgeNote(text: String, file: URL, root: URL) -> LearningCard? {
        let lines = text.components(separatedBy: .newlines)
        var typeVal = ""
        var summary = ""
        var maturity: String?
        var bodyStart = 0

        if lines.first?.trimmingCharacters(in: .whitespaces) == "---" {
            for i in 1..<lines.count {
                let line = lines[i].trimmingCharacters(in: .whitespaces)
                if line == "---" {
                    bodyStart = i + 1
                    break
                }
                if line.hasPrefix("type:") {
                    typeVal = cleanYAMLValue(String(line.dropFirst(5)))
                } else if line.hasPrefix("summary:") {
                    summary = cleanYAMLValue(String(line.dropFirst(8)))
                } else if line.hasPrefix("maturity:") {
                    maturity = cleanYAMLValue(String(line.dropFirst(9)))
                }
            }
        }

        if typeVal == "moc" { return nil }

        let title = file.deletingPathExtension().lastPathComponent
        var snippet = summary
        if snippet.isEmpty {
            let bodyLines = lines.dropFirst(bodyStart)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix(">") && !$0.hasPrefix("!") && !$0.hasPrefix("|") }
            snippet = bodyLines.first ?? ""
        }
        guard !snippet.isEmpty else { return nil }

        let kind: LearningCard.Kind = switch typeVal.lowercased() {
        case "vocab": .vocab
        case "claim": .claim
        case "concept": .concept
        case "quote": .quote
        case "affirmation": .affirmation
        default: .learning
        }

        let relPath = relativePath(of: file, under: root)
        let components = relPath.split(separator: "/")
        let topicTag = components.count >= 3 ? String(components[1]) : nil

        return LearningCard(
            id: relPath,
            title: title,
            kind: kind,
            snippet: snippet,
            tag: topicTag,
            sourcePath: relPath,
            maturity: maturity
        )
    }

    private static func frontmatterEndIndex(in lines: [String]) -> Int {
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return 0 }
        for i in 1..<lines.count {
            if lines[i].trimmingCharacters(in: .whitespaces) == "---" {
                return i + 1
            }
        }
        return 0
    }

    private static func stripBold(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("**") && s.hasSuffix("**") && s.count >= 4 {
            s = String(s.dropFirst(2).dropLast(2))
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private static func stripItalics(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("*") && s.hasSuffix("*") && s.count >= 2 && !s.hasPrefix("**") {
            s = String(s.dropFirst().dropLast())
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private static func cleanYAMLValue(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            s = String(s.dropFirst().dropLast())
        }
        return s
    }

    private static func sortedMarkdownFiles(under directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        var files: [URL] = []
        for case let file as URL in enumerator where file.pathExtension == "md" {
            files.append(file.standardizedFileURL)
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private static func relativePath(of file: URL, under root: URL) -> String {
        let stdFile = file.standardizedFileURL.path
        let stdRoot = root.standardizedFileURL.path
        let prefix = stdRoot.hasSuffix("/") ? stdRoot : stdRoot + "/"
        if stdFile.hasPrefix(prefix) {
            return String(stdFile.dropFirst(prefix.count))
        }
        return file.lastPathComponent
    }

    /// Content-derived card ID (FNV-1a 64-bit) so inserting or deleting lines above a card
    /// never shifts IDs or scrambles SRS review history.
    private static func stableID(relPath: String, key: String, seen: inout [String: Int]) -> String {
        let normalized = key
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in normalized.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let base = "\(relPath)#\(String(hash, radix: 16, uppercase: false))"
        let count = seen[base, default: 0] + 1
        seen[base] = count
        return count == 1 ? base : "\(base)-\(count)"
    }
}
