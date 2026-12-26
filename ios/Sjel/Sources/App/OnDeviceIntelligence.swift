import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// On-device Apple Intelligence helpers powered by `FoundationModels`.
/// Runs completely locally with zero network calls or external model downloads.
enum OnDeviceIntelligence {
    struct QuickNoteMeta: Sendable, Equatable {
        let title: String
        let tags: [String]
    }

    struct InboxTriageSuggestion: Sendable, Equatable {
        let title: String
        let summary: String
        let destinationFolder: String
        let tags: [String]
        let isOnDeviceModel: Bool

        var clipboardSummary: String {
            var lines = [
                "Title: \(title)",
                "Folder: \(destinationFolder)",
                "Summary: \(summary)",
            ]
            if !tags.isEmpty {
                lines.append("Tags: " + tags.map { "#\($0)" }.joined(separator: " "))
            }
            return lines.joined(separator: "\n")
        }
    }

    static let inboxDestinationFolders: [String] = [
        "Projects",
        "Areas",
        "Areas/Housing",
        "Atlas",
        "Atlas/Items",
        "Atlas/Events/Trips",
        "Journal",
        "Resources",
        "Resources/Archive",
    ]

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if case .available = SystemLanguageModel.default.availability {
            return true
        }
        #endif
        return false
    }

    #if canImport(FoundationModels)
    @Generable
    struct GeneratedNoteMeta {
        @Guide(description: "Concise 2 to 6 word title for an Obsidian inbox note, no quotes or punctuation.")
        var title: String
        @Guide(description: "Up to 3 short lowercase single-word tags without # prefix.")
        var tags: [String]
    }

    @Generable
    struct GeneratedVocabExample {
        @Guide(description: "One natural, memorable example sentence using the vocabulary word.")
        var sentence: String
    }

    @Generable
    struct GeneratedInboxTriage {
        @Guide(description: "Concise 2 to 6 word title for the filed note, no quotes or punctuation.")
        var title: String
        @Guide(description: "One short sentence summarizing the core takeaway of the note.")
        var summary: String
        @Guide(description: "Best Obsidian vault destination folder: one of Projects, Areas, Areas/Housing, Atlas, Atlas/Items, Atlas/Events/Trips, Journal, Resources, Resources/Archive.")
        var destinationFolder: String
        @Guide(description: "Up to 3 short lowercase single-word tags without # prefix.")
        var tags: [String]
    }

    @MainActor
    private final class SessionCache {
        static let shared = SessionCache()
        private var quickNoteSession: LanguageModelSession?
        private var inboxTriageSession: LanguageModelSession?

        private static let quickNoteInstructions =
            "You organize personal Obsidian inbox notes. Respond concisely in the same language as the note."

        private static var inboxTriageInstructions: String {
            let folderList = OnDeviceIntelligence.inboxDestinationFolders.joined(separator: ", ")
            return "You triage personal Obsidian inbox notes. Respond concisely in the same language as the note. Choose destinationFolder from: \(folderList)."
        }

        func makeQuickNoteSession() -> LanguageModelSession {
            LanguageModelSession(instructions: Self.quickNoteInstructions)
        }

        func makeInboxTriageSession() -> LanguageModelSession {
            LanguageModelSession(instructions: Self.inboxTriageInstructions)
        }

        func prewarmQuickNote() {
            guard OnDeviceIntelligence.isAvailable else { return }
            if quickNoteSession == nil {
                quickNoteSession = makeQuickNoteSession()
            }
            quickNoteSession?.prewarm()
        }

        func prewarmInboxTriage() {
            guard OnDeviceIntelligence.isAvailable else { return }
            if inboxTriageSession == nil {
                inboxTriageSession = makeInboxTriageSession()
            }
            inboxTriageSession?.prewarm()
        }

        func acquireQuickNoteSession() -> (session: LanguageModelSession, isCached: Bool) {
            if let existing = quickNoteSession, !existing.isResponding {
                return (existing, true)
            }
            if quickNoteSession == nil {
                let created = makeQuickNoteSession()
                quickNoteSession = created
                return (created, true)
            }
            return (makeQuickNoteSession(), false)
        }

        func acquireInboxTriageSession() -> (session: LanguageModelSession, isCached: Bool) {
            if let existing = inboxTriageSession, !existing.isResponding {
                return (existing, true)
            }
            if inboxTriageSession == nil {
                let created = makeInboxTriageSession()
                inboxTriageSession = created
                return (created, true)
            }
            return (makeInboxTriageSession(), false)
        }

        func resetQuickNoteSession() {
            guard OnDeviceIntelligence.isAvailable else {
                quickNoteSession = nil
                return
            }
            let fresh = makeQuickNoteSession()
            fresh.prewarm()
            quickNoteSession = fresh
        }

        func resetInboxTriageSession() {
            guard OnDeviceIntelligence.isAvailable else {
                inboxTriageSession = nil
                return
            }
            let fresh = makeInboxTriageSession()
            fresh.prewarm()
            inboxTriageSession = fresh
        }
    }
    #endif

    // MARK: - Prewarming & Streaming

    /// Prewarms the quick-note metadata session when the Quick Capture sheet opens.
    @MainActor
    static func prewarmQuickNote() {
        #if canImport(FoundationModels)
        SessionCache.shared.prewarmQuickNote()
        #endif
    }

    /// Prewarms the inbox triage session when Inbox Triage or a detail sheet opens.
    @MainActor
    static func prewarmInboxTriage() {
        #if canImport(FoundationModels)
        SessionCache.shared.prewarmInboxTriage()
        #endif
    }

    /// Pure deterministic quick-note title & tag fallback, testable without `FoundationModels`.
    static func fallbackQuickNoteMeta(for text: String) -> QuickNoteMeta? {
        guard let triage = fallbackInboxTriage(for: text, currentTitle: nil) else { return nil }
        return QuickNoteMeta(title: triage.title, tags: triage.tags)
    }

    /// Streams quick-note title & tags smoothly as they generate on-device, with deterministic local fallback.
    @MainActor
    static func streamQuickNoteMeta(
        for text: String,
        onPartial: @MainActor (QuickNoteMeta) -> Void
    ) async -> QuickNoteMeta? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fallback = fallbackQuickNoteMeta(for: trimmed)

        guard isAvailable else {
            if let fallback { onPartial(fallback) }
            return fallback
        }

        #if canImport(FoundationModels)
        let acquired = SessionCache.shared.acquireQuickNoteSession()
        do {
            var latest: QuickNoteMeta?
            let stream = acquired.session.streamResponse(
                to: "Suggest a short title and up to 3 tags for this note:\n\n\(trimmed.prefix(1200))",
                generating: GeneratedNoteMeta.self
            )
            for try await snapshot in stream {
                if Task.isCancelled { break }
                let rawTitle = (snapshot.content.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let rawTags = snapshot.content.tags ?? []
                let cleanedTags = normalizeTags(rawTags)
                if !rawTitle.isEmpty || !cleanedTags.isEmpty {
                    let meta = QuickNoteMeta(
                        title: rawTitle.isEmpty ? (fallback?.title ?? "") : rawTitle,
                        tags: cleanedTags.isEmpty ? (fallback?.tags ?? []) : cleanedTags
                    )
                    latest = meta
                    onPartial(meta)
                }
            }
            if acquired.isCached {
                SessionCache.shared.resetQuickNoteSession()
            }
            if let latest { return latest }
        } catch {
            if acquired.isCached {
                SessionCache.shared.resetQuickNoteSession()
            }
        }
        #endif

        if let fallback { onPartial(fallback) }
        return fallback
    }

    /// Streams an inbox triage suggestion smoothly on-device, falling back deterministically when unavailable.
    @MainActor
    static func streamInboxTriage(
        for text: String,
        currentTitle: String? = nil,
        onPartial: @MainActor (InboxTriageSuggestion) -> Void
    ) async -> InboxTriageSuggestion? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = fallbackInboxTriage(for: text, currentTitle: currentTitle)
        guard !trimmed.isEmpty else {
            if let fallback { onPartial(fallback) }
            return fallback
        }
        guard isAvailable else {
            if let fallback { onPartial(fallback) }
            return fallback
        }

        #if canImport(FoundationModels)
        let acquired = SessionCache.shared.acquireInboxTriageSession()
        do {
            var latest: InboxTriageSuggestion?
            let titleContext = currentTitle.map { "Current filename: \($0)\n\n" } ?? ""
            let stream = acquired.session.streamResponse(
                to: "Triage this inbox note and suggest a clean title, 1-sentence summary, destination folder, and up to 3 tags:\n\n\(titleContext)\(trimmed.prefix(1600))",
                generating: GeneratedInboxTriage.self
            )
            for try await snapshot in stream {
                if Task.isCancelled { break }
                let partialTitle = snapshot.content.title ?? ""
                let partialSummary = snapshot.content.summary ?? ""
                let partialFolder = snapshot.content.destinationFolder ?? ""
                let partialTags = snapshot.content.tags ?? []
                if !partialTitle.isEmpty || !partialSummary.isEmpty || !partialFolder.isEmpty || !partialTags.isEmpty {
                    let suggestion = normalizeInboxTriage(
                        title: partialTitle,
                        summary: partialSummary,
                        destinationFolder: partialFolder,
                        tags: partialTags,
                        fallback: fallback,
                        isOnDeviceModel: true
                    )
                    latest = suggestion
                    onPartial(suggestion)
                }
            }
            if acquired.isCached {
                SessionCache.shared.resetInboxTriageSession()
            }
            if let latest { return latest }
        } catch {
            if acquired.isCached {
                SessionCache.shared.resetInboxTriageSession()
            }
        }
        #endif

        if let fallback { onPartial(fallback) }
        return fallback
    }

    static func suggestVocabExample(word: String, definition: String) async -> String? {
        let cleanWord = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanWord.isEmpty, isAvailable else { return nil }
        #if canImport(FoundationModels)
        do {
            let session = LanguageModelSession(
                instructions: "Write one clear, natural example sentence using the given word or phrase."
            )
            let prompt = definition.isEmpty
                ? "Word: \(cleanWord)"
                : "Word: \(cleanWord)\nMeaning: \(definition)"
            let response = try await session.respond(to: prompt, generating: GeneratedVocabExample.self)
            return response.content.sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    static func summarizeRecentMoods(_ entries: [MoodEntry]) async -> String? {
        guard entries.count >= 3, isAvailable else { return nil }
        #if canImport(FoundationModels)
        let lines = entries.prefix(14).map { entry in
            let day = entry.date.formatted(date: .abbreviated, time: .shortened)
            let triggers = entry.triggers.isEmpty ? "" : " (\(entry.triggers.joined(separator: ", ")))"
            return "- \(day): \(entry.mood.title)\(triggers)"
        }.joined(separator: "\n")
        do {
            let session = LanguageModelSession(
                instructions: "Summarize recent personal mood check-ins in 2 calm, grounded sentences. Do not give medical advice."
            )
            let response = try await session.respond(to: "Recent check-ins:\n\(lines)")
            return response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    /// Pure deterministic inbox triage fallback, testable without `FoundationModels`.
    static func fallbackInboxTriage(for text: String, currentTitle: String? = nil) -> InboxTriageSuggestion? {
        let parsed = parseFrontmatterAndBody(text)
        let cleanedCurrentTitle = stripTimestampPrefix(currentTitle ?? "")
        let heading = firstHeading(in: parsed.body)
        let contentLines = meaningfulLines(in: parsed.body)

        guard !cleanedCurrentTitle.isEmpty || heading != nil || !contentLines.isEmpty || !(parsed.fields["summary"] ?? "").isEmpty else {
            return nil
        }

        let rawTitle: String
        if let heading, !isGenericInboxTitle(heading) {
            rawTitle = heading
        } else if !cleanedCurrentTitle.isEmpty && !isGenericInboxTitle(cleanedCurrentTitle) {
            rawTitle = cleanedCurrentTitle
        } else if let firstLine = contentLines.first {
            rawTitle = firstLine.split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
        } else {
            rawTitle = cleanedCurrentTitle.isEmpty ? "Untitled Note" : cleanedCurrentTitle
        }

        let rawSummary: String
        if let fmSummary = parsed.fields["summary"], !fmSummary.isEmpty {
            rawSummary = fmSummary
        } else if let firstSentence = firstSummaryLine(in: contentLines) {
            rawSummary = firstSentence
        } else {
            rawSummary = rawTitle
        }

        let combinedLower = ([rawTitle, parsed.body, parsed.fields["type"] ?? "", parsed.fields["source"] ?? ""]
            .joined(separator: " "))
            .lowercased()
        let folder = inferDestinationFolder(lowerText: combinedLower, frontmatter: parsed.fields)
        let tags = inferTags(from: parsed.body, frontmatterTags: parsed.tags, folder: folder)

        return normalizeInboxTriage(
            title: rawTitle,
            summary: rawSummary,
            destinationFolder: folder,
            tags: tags,
            fallback: nil,
            isOnDeviceModel: false
        )
    }

    static func normalizeInboxTriage(
        title: String,
        summary: String,
        destinationFolder: String,
        tags: [String],
        fallback: InboxTriageSuggestion?,
        isOnDeviceModel: Bool
    ) -> InboxTriageSuggestion {
        let cleanedTitle = Vault.sanitizeFilename(
            title.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "\"'“”"))),
            fallback: fallback?.title ?? "Untitled Note"
        )
        let collapsedSummary = summary
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let finalSummary: String
        if collapsedSummary.isEmpty {
            finalSummary = fallback?.summary ?? cleanedTitle
        } else if collapsedSummary.count > 160 {
            finalSummary = String(collapsedSummary.prefix(157)).trimmingCharacters(in: .whitespaces) + "…"
        } else {
            finalSummary = collapsedSummary
        }

        let normalizedFolder = normalizeDestinationFolder(destinationFolder) ?? fallback?.destinationFolder ?? "Resources"
        let normalizedTags = normalizeTags(tags)
        let finalTags = normalizedTags.isEmpty ? (fallback?.tags ?? []) : normalizedTags

        return InboxTriageSuggestion(
            title: cleanedTitle,
            summary: finalSummary,
            destinationFolder: normalizedFolder,
            tags: finalTags,
            isOnDeviceModel: isOnDeviceModel
        )
    }

    /// Normalizes a candidate vault-relative folder path, rejecting traversal or empty paths.
    static func normalizeDestinationFolder(_ raw: String) -> String? {
        let trimmed = raw
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "/\"'")))
        guard !trimmed.isEmpty else { return nil }
        if let exact = inboxDestinationFolders.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return exact
        }
        let segments = trimmed.split(separator: "/").map { String($0).trimmingCharacters(in: .whitespaces) }
        guard !segments.isEmpty,
              segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains(":") }) else {
            return nil
        }
        return segments.joined(separator: "/")
    }

    static func normalizeTags(_ rawTags: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in rawTags {
            let stripped = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "#", with: "")
                .lowercased()
            let allowed = stripped.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }
            let clean = String(String.UnicodeScalarView(allowed)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            guard clean.count >= 2, seen.insert(clean).inserted else { continue }
            result.append(clean)
            if result.count == 3 { break }
        }
        return result
    }

    /// Inserts suggested YAML tags into frontmatter if the note has frontmatter without a `tags:` block.
    static func applySuggestedTags(_ tags: [String], to noteContent: String) -> String {
        let cleanTags = normalizeTags(tags)
        guard !cleanTags.isEmpty, noteContent.hasPrefix("---\n") else { return noteContent }
        let searchStart = noteContent.index(noteContent.startIndex, offsetBy: 4)
        guard let endRange = noteContent.range(of: "\n---\n", range: searchStart..<noteContent.endIndex) else {
            return noteContent
        }
        let head = String(noteContent[searchStart..<endRange.lowerBound])
        let hasTags = head.split(separator: "\n").contains { $0.hasPrefix("tags:") }
        guard !hasTags else { return noteContent }
        let tagBlock = "\ntags:\n" + cleanTags.map { "  - \($0)" }.joined(separator: "\n")
        return "---\n" + head + tagBlock + "\n---\n" + String(noteContent[endRange.upperBound...])
    }

    // MARK: - Deterministic Triage Helpers

    private struct ParsedNote {
        let fields: [String: String]
        let tags: [String]
        let body: String
    }

    private static func parseFrontmatterAndBody(_ text: String) -> ParsedNote {
        guard text.hasPrefix("---\n") else {
            return ParsedNote(fields: [:], tags: [], body: text)
        }
        let start = text.index(text.startIndex, offsetBy: 4)
        guard let end = text.range(of: "\n---\n", range: start..<text.endIndex) else {
            return ParsedNote(fields: [:], tags: [], body: text)
        }
        let head = String(text[start..<end.lowerBound])
        let body = String(text[end.upperBound...])
        var fields: [String: String] = [:]
        var tags: [String] = []
        var readingTags = false
        for rawLine in head.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if readingTags {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("- ") {
                    tags.append(String(trimmed.dropFirst(2)).trimmingCharacters(in: CharacterSet.whitespaces.union(.init(charactersIn: "\"'"))))
                    continue
                } else if !trimmed.isEmpty {
                    readingTags = false
                }
            }
            guard !line.hasPrefix(" "), !line.hasPrefix("-"), let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            var value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            if key == "tags" {
                if value.isEmpty {
                    readingTags = true
                } else {
                    let inline = value.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                    tags.append(contentsOf: inline.split(separator: ",").map { String($0) })
                }
            } else {
                fields[key] = value
            }
        }
        return ParsedNote(fields: fields, tags: tags, body: body)
    }

    private static func stripTimestampPrefix(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}(_[0-9]{4})?(\s+|$)"#, options: .regularExpression) else {
            return trimmed
        }
        return String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isGenericInboxTitle(_ title: String) -> Bool {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.isEmpty || lower == "quick note" || lower == "untitled" || lower == "note" || lower.hasPrefix("reel ")
    }

    private static func firstHeading(in body: String) -> String? {
        for line in body.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let heading = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                if !heading.isEmpty { return heading }
            }
        }
        return nil
    }

    private static func meaningfulLines(in body: String) -> [String] {
        body.split(separator: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                  !line.hasPrefix("#"),
                  !line.hasPrefix("http://"),
                  !line.hasPrefix("https://"),
                  !(line.hasPrefix("[") && line.contains("](http")) else {
                return nil
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            return line
        }
    }

    private static func firstSummaryLine(in lines: [String]) -> String? {
        guard let first = lines.first else { return nil }
        if let end = first.firstIndex(where: { $0 == "." || $0 == "!" || $0 == "?" }) {
            let sentence = String(first[...end]).trimmingCharacters(in: .whitespaces)
            if sentence.count >= 12 { return sentence }
        }
        return first
    }

    private static func inferDestinationFolder(lowerText: String, frontmatter: [String: String]) -> String {
        if frontmatter["type"]?.lowercased() == "reel" {
            return "Resources"
        }
        let rules: [(folder: String, keywords: [String])] = [
            ("Atlas/Events/Trips", ["flight", "train", "hotel", "trip", "boarding", "airport", "bahn", "reise", "flug", "zug"]),
            ("Areas/Housing", ["flat", "apartment", "rent", "furniture", "room", "sofa", "desk", "wohnung", "miete", "zimmer", "möbel"]),
            ("Atlas/Items", ["warranty", "receipt", "purchase", "vanmoof", "bike", "item", "garantie", "kauf", "rechnung"]),
            ("Projects", ["project", "todo", "milestone", "roadmap", "implement", "build", "ship", "fix", "projekt", "aufgabe"]),
            ("Journal", ["journal", "reflect", "mood", "gratitude", "feeling", "tagebuch", "stimmung"]),
            ("Resources/Archive", ["archived", "completed", "done", "erledigt"]),
        ]
        for rule in rules where rule.keywords.contains(where: { lowerText.contains($0) }) {
            return rule.folder
        }
        return "Resources"
    }

    private static func inferTags(from body: String, frontmatterTags: [String], folder: String) -> [String] {
        var candidates = frontmatterTags
        // Extract inline #hashtags (avoiding markdown headings and URL fragments)
        for token in body.split(whereSeparator: \.isWhitespace) {
            if token.hasPrefix("#"), !token.hasPrefix("##"), token.count >= 3 {
                candidates.append(String(token.dropFirst()))
            }
        }
        let existing = normalizeTags(candidates)
        if !existing.isEmpty { return existing }

        let folderTag: String? = switch folder {
        case "Atlas/Events/Trips": "travel"
        case "Areas/Housing": "housing"
        case "Atlas/Items": "item"
        case "Projects": "project"
        case "Journal": "journal"
        case "Resources/Archive": "archive"
        default: nil
        }

        let stopWords: Set<String> = [
            "the", "and", "for", "with", "that", "this", "from", "have", "into", "about", "your", "just",
            "will", "what", "when", "where", "there", "their", "been", "were", "also", "more", "some",
            "note", "quick", "reel", "http", "https", "www", "com",
            "der", "die", "das", "und", "für", "mit", "eine", "einen", "einem", "nicht", "auch", "noch", "aber", "oder", "sind", "wird",
        ]
        let words = body.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 4 && !stopWords.contains($0) && Int($0) == nil }

        var derived: [String] = []
        if let folderTag { derived.append(folderTag) }
        derived.append(contentsOf: words)
        return normalizeTags(derived)
    }
}
