import Foundation
#if canImport(FoundationModels)
import FoundationModels
import SjelKit
#endif
import VaultIntakeKit

/// On-device Apple Intelligence helpers for Sjel for Mac, with deterministic local fallbacks.
enum MacOnDeviceIntelligence {
    struct ReferenceNoteDraft: Equatable, Sendable {
        let title: String
        let summary: String
        let tags: [String]
        let usedFoundationModel: Bool

        init(title: String, summary: String, tags: [String], usedFoundationModel: Bool = false) {
            self.title = title
            self.summary = summary
            self.tags = tags
            self.usedFoundationModel = usedFoundationModel
        }
    }

    struct DocumentFilingSuggestion: Equatable, Sendable {
        let date: String
        let counterparty: String
        let suggestedFilename: String
        let targetFolder: String
        let summary: String
        let usedFoundationModel: Bool

        init(
            date: String,
            counterparty: String,
            suggestedFilename: String,
            targetFolder: String,
            summary: String,
            usedFoundationModel: Bool = false
        ) {
            self.date = date
            self.counterparty = counterparty
            self.suggestedFilename = suggestedFilename
            self.targetFolder = targetFolder
            self.summary = summary
            self.usedFoundationModel = usedFoundationModel
        }
    }

    struct AssistantReply: Equatable, Sendable {
        let text: String
        let usedFoundationModel: Bool
        let sources: [String]
    }

    static let allowedDocumentFolders: [String] =
        ["Finance", "Contracts", "Housing", "Health", "Work", "Education", "Travel"].map(FilingReview.folder(forArea:))
            + ["Library", "Identity", "Inbox"]

    /// What belongs where. Without it the model files a job contract under Contracts.
    private static let documentFolderGuide = [
        ("Work", "every paper from an employer, such as an employment contract, a payslip, a reference or an application"),
        ("Contracts", "mobile, internet, energy and membership contracts"),
        ("Finance", "bank, tax, insurance and invoices"),
        ("Housing", "flat and rent"),
        ("Health", "doctor and health insurer"),
        ("Education", "school and university"),
        ("Travel", "tickets and bookings"),
    ].map { "\(FilingReview.folder(forArea: $0.0)): \($0.1)." }.joined(separator: " ")
        + " Identity: passport, ID card, certificates of birth or residence. Library: manuals and articles. Inbox: anything else."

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
    struct GeneratedVocabExample {
        @Guide(description: "One natural, memorable example sentence using the vocabulary word.")
        var sentence: String
    }

    @Generable
    struct GeneratedReferenceNote {
        @Guide(description: "Concise 2 to 7 word title for an Obsidian reference note, plain text without quotes or punctuation.")
        var title: String
        @Guide(description: "One or two concise sentences summarizing the key information captured in the screenshot or photo.")
        var summary: String
        @Guide(description: "Up to 4 short lowercase single-word tags without # prefix.")
        var tags: [String]
    }

    @Generable
    struct GeneratedDocumentFiling {
        @Guide(description: "Document date in YYYY-MM-DD format, or empty string if no clear date appears.")
        var date: String
        @Guide(description: "Concise issuer, company, institution, or sender name, or empty string if unclear.")
        var counterparty: String
        @Guide(description: "Clean descriptive filename without path separators, ending in .pdf, e.g. '2026-03-14 Beispiel Rechnung.pdf'.")
        var suggestedFilename: String
        @Guide(description: "Best target folder, copied exactly from the list in the instructions.")
        var targetFolder: String
        @Guide(description: "One concise sentence summarizing what this document is.")
        var summary: String
    }

    #endif

    /// Heuristic for surfacing the "Ask Sjel (On-Device)" option in Command Palette.
    static func looksLikeQuestion(_ rawQuery: String) -> Bool {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return false }
        if trimmed.hasSuffix("?") || trimmed.hasPrefix("?") { return true }
        let lower = trimmed.lowercased()
        let questionStarts = [
            "what ", "when ", "where ", "who ", "why ", "how ", "which ",
            "do i ", "are there ", "is there ", "any ", "show me ", "summarize ",
            "brief", "security", "trip", "trips", "flight", "train", "project", "projects", "update", "updates"
        ]
        if questionStarts.contains(where: { lower.hasPrefix($0) }) { return true }
        return trimmed.split(whereSeparator: \.isWhitespace).count >= 3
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

    static func suggestReferenceNote(from ocrText: String) async -> ReferenceNoteDraft {
        let fallback = fallbackReferenceNote(from: ocrText)
        let trimmed = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isAvailable else { return fallback }
        #if canImport(FoundationModels)
        do {
            let session = LanguageModelSession(
                instructions: "You turn OCR text from personal screenshots and reference photos into clean Obsidian inbox notes. Respond concisely in the same language as the OCR text."
            )
            let response = try await session.respond(
                to: "Create a concise title, 1-2 sentence summary, and up to 4 tags from this extracted text:\n\n\(trimmed.prefix(2400))",
                generating: GeneratedReferenceNote.self
            )
            let title = cleanTitle(response.content.title)
            let summary = collapseWhitespace(response.content.summary)
            let tags = normalizeTags(response.content.tags)
            return ReferenceNoteDraft(
                title: title.isEmpty ? fallback.title : title,
                summary: summary.isEmpty ? fallback.summary : summary,
                tags: tags.isEmpty ? fallback.tags : tags,
                usedFoundationModel: true
            )
        } catch {
            return fallback
        }
        #else
        return fallback
        #endif
    }

    static func suggestDocumentFiling(from ocrText: String, currentFilename: String) async -> DocumentFilingSuggestion {
        let fallback = fallbackDocumentFiling(from: ocrText, currentFilename: currentFilename)
        let trimmed = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isAvailable else { return fallback }
        #if canImport(FoundationModels)
        do {
            let session = LanguageModelSession(
                instructions: """
                You suggest personal document filing metadata from scanned PDF text. \
                Choose targetFolder only from: \(allowedDocumentFolders.joined(separator: ", ")). \
                \(documentFolderGuide) \
                Never invent dates or organizations not supported by the text.
                """
            )
            let response = try await session.respond(
                to: "Current filename: \(currentFilename)\n\nDocument text:\n\(trimmed.prefix(3000))",
                generating: GeneratedDocumentFiling.self
            )
            let date = normalizedISODate(response.content.date) ?? fallback.date
            let counterparty = cleanInlineField(response.content.counterparty, maxLength: 60)
            let resolvedCounterparty = counterparty.isEmpty ? fallback.counterparty : counterparty
            let targetFolder = employerFolder(for: trimmed) ?? normalizeDocumentFolder(response.content.targetFolder) ?? fallback.targetFolder
            let suggestedFilename = sanitizePDFFilename(response.content.suggestedFilename) ?? fallback.suggestedFilename
            let summary = collapseWhitespace(response.content.summary)
            return DocumentFilingSuggestion(
                date: date,
                counterparty: resolvedCounterparty,
                suggestedFilename: suggestedFilename,
                targetFolder: targetFolder,
                summary: summary.isEmpty ? fallback.summary : summary,
                usedFoundationModel: true
            )
        } catch {
            return fallback
        }
        #else
        return fallback
        #endif
    }

    // MARK: - Read-only workspace answers

    /// Keep the query and all workspace data outside model sessions.
    static func assistantReply(
        for query: String,
        vaultRoot: URL? = nil,
        trips: TripModel? = nil,
        now: Date = Date()
    ) async -> AssistantReply {
        let lower = query.lowercased()
        let asksSecurity = lower.contains("security") || lower.contains("digest") || lower.contains("vuln")
            || lower.contains("cve") || lower.contains("posture") || lower.contains("harden")
            || lower.contains("alert") || lower.contains("scan")
        let asksProjects = lower.contains("project") || lower.contains("repo") || lower.contains("developer")
            || lower.contains("library") || lower.contains("libraries") || lower.contains("update")
            || lower.contains("package") || lower.contains("dependency")
        let asksTrips = lower.contains("trip") || lower.contains("travel") || lower.contains("train")
            || lower.contains("flight") || lower.contains("bahn") || lower.split(whereSeparator: { !$0.isLetter }).contains("ice")
            || lower.contains("ticket") || lower.contains("next leg") || lower.contains("departure")

        let includeAll = !asksSecurity && !asksProjects && !asksTrips
        return await workspaceSummary(
            security: asksSecurity || includeAll, projects: asksProjects || includeAll,
            trips: asksTrips || includeAll ? tripSummary(trips, vaultRoot: vaultRoot, now: now) : nil, vaultRoot: vaultRoot
        )
    }

    /// The next leg of the trips that every screen shows. Another vault without `trips` has its own, and never asks the homelab.
    @MainActor private static func tripSummary(_ trips: TripModel?, vaultRoot: URL?, now: Date) async -> String {
        let trips = trips ?? (vaultRoot == nil ? .shared : TripModel(store: nil))
        await trips.load(root: vaultRoot ?? resolveDefaultVaultRoot())
        // Without a copy, for example before Today was open, only the homelab knows the trip.
        if trips.copy == nil { await trips.refresh() }
        let ahead = trips.legs(now: now).ahead(now: now)
        guard let next = ahead.nextDeparture(now: now) ?? ahead.first else {
            return ["Trips: No upcoming legs.", trips.notice(now: now)].compactMap { $0 }.joined(separator: " ")
        }
        let route = next.route.map { " (\($0))" } ?? "", time = next.time.startText().map { ", \($0)" } ?? ", no time in the plan"
        var line = "Next trip: \(next.code)\(route) on \(next.dayText)\(time) — \(next.tripTitle)."
        if ahead.count > 1 { line += " \(sjelCount(ahead.count - 1, "more leg")) ahead." }
        if next.isFromHomelab, let notice = trips.notice(now: now) { line += " \(notice)" }
        return line
    }

    @concurrent
    private static func workspaceSummary(
        security: Bool, projects: Bool, trips: String?, vaultRoot: URL?
    ) async -> AssistantReply {
        var sections: [String] = []
        var sources: [String] = []

        if security || projects {
            let folder = (vaultRoot ?? resolveDefaultVaultRoot()).appending(path: SjelPaths.securityRelativePath)
            let decisions = SecurityDecisions.load(folder: folder)
            sources.append("Needs You")
            sections.append(securitySummary(decisions))
            if projects {
                sources.append("Developer Projects")
                let groups = decisions.projectGroups
                if !groups.isEmpty {
                    let total = groups.reduce(0) { $0 + $1.projectCount }
                    let names = groups.prefix(4).map { "\($0.name) (\($0.projectCount))" }
                    sections.append("Projects: \(total). \(names.joined(separator: ", ")).")
                }
                if decisions.issue == nil {
                    let names = Set(decisions.manualGroups.flatMap(\.projects))
                    if !names.isEmpty {
                        sections.append("Manual updates: " + names.sorted().prefix(3).joined(separator: ", ") + ".")
                    }
                }
            }
        }

        if let trips {
            sources.append("Upcoming Trips")
            sections.append(trips)
        }

        return AssistantReply(
            text: sections.joined(separator: "\n"),
            usedFoundationModel: false,
            sources: sources
        )
    }

    private static func securitySummary(_ decisions: SecurityDecisions) -> String {
        if let issue = decisions.issue {
            return "Security: \(issue)" + (decisions.count > 0 ? " Pending decisions: \(decisions.count)." : "")
        }
        guard decisions.count > 0 else { return "Security: no pending decisions." }
        return "Security: \(decisions.count) to review. \(decisions.firstTitle)"
    }

    static func dailyBrief(vaultRoot: URL? = nil, trips: TripModel? = nil, now: Date = Date()) async -> AssistantReply {
        await workspaceSummary(security: true, projects: false, trips: tripSummary(trips, vaultRoot: vaultRoot, now: now), vaultRoot: vaultRoot)
    }
}
