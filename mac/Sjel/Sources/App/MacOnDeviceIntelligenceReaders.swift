import Foundation
import SjelKit
import VaultIntakeKit

extension MacOnDeviceIntelligence {
    // MARK: - Read-Only Local Context Readers

    static func resolveDefaultVaultRoot() -> URL {
        SjelPaths.vault
    }

    static func fallbackReferenceNote(from ocrText: String) -> ReferenceNoteDraft {
        let lines = meaningfulLines(from: ocrText)
        let titleLine = lines.first(where: { !isNoiseStatusLine($0) }) ?? lines.first
        let title = titleLine.map { truncateOnWordBoundary(cleanTitle($0), maxLength: 60) } ?? ""
        let resolvedTitle = title.isEmpty ? "Extracted Reference" : title

        let summary: String
        if lines.isEmpty {
            summary = "Reference captured from photo."
        } else {
            let joined = lines.prefix(3).joined(separator: " — ")
            summary = truncateOnWordBoundary(collapseWhitespace(joined), maxLength: 220)
        }

        let tags = inferReferenceTags(from: ocrText)
        return ReferenceNoteDraft(
            title: resolvedTitle,
            summary: summary,
            tags: tags,
            usedFoundationModel: false
        )
    }

    static func fallbackDocumentFiling(from ocrText: String, currentFilename: String) -> DocumentFilingSuggestion {
        let lines = meaningfulLines(from: ocrText)
        let date = extractFirstDate(from: ocrText) ?? ""
        let targetFolder = inferDocumentFolder(from: ocrText)
        let counterparty = extractCounterparty(from: lines) ?? ""
        let docLabel = inferDocumentLabel(from: ocrText)

        let rawStem = ((currentFilename as NSString).deletingPathExtension)
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        let cleanedCurrentStem = cleanInlineField(rawStem, maxLength: 64)

        var nameParts: [String] = []
        if !date.isEmpty { nameParts.append(date) }
        if !counterparty.isEmpty { nameParts.append(counterparty) }
        if let docLabel {
            if !counterparty.localizedCaseInsensitiveContains(docLabel) {
                nameParts.append(docLabel)
            }
        } else if nameParts.isEmpty || (nameParts.count == 1 && !date.isEmpty) {
            if !cleanedCurrentStem.isEmpty && !isGenericScanStem(cleanedCurrentStem) {
                nameParts.append(cleanedCurrentStem)
            } else if let firstLine = lines.first {
                let snippet = truncateOnWordBoundary(cleanTitle(firstLine), maxLength: 40)
                if !snippet.isEmpty { nameParts.append(snippet) }
            }
        }

        let candidateName = nameParts.isEmpty ? (cleanedCurrentStem.isEmpty ? "Document" : cleanedCurrentStem) : nameParts.joined(separator: " ")
        let suggestedFilename = sanitizePDFFilename(candidateName) ?? "Document.pdf"

        let summary: String
        if !counterparty.isEmpty, let docLabel {
            summary = date.isEmpty ? "\(docLabel) from \(counterparty)." : "\(docLabel) from \(counterparty) dated \(date)."
        } else if let first = lines.first {
            summary = truncateOnWordBoundary(lines.prefix(2).joined(separator: " — "), maxLength: 180)
            _ = first
        } else {
            summary = "Scanned PDF document (\(currentFilename))."
        }

        return DocumentFilingSuggestion(
            date: date,
            counterparty: counterparty,
            suggestedFilename: suggestedFilename,
            targetFolder: targetFolder,
            summary: summary,
            usedFoundationModel: false
        )
    }

    // MARK: - Helpers

    static func meaningfulLines(from text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { collapseWhitespace($0) }
            .filter { line in
                line.contains(where: { $0.isLetter || $0.isNumber })
            }
    }

    static func isNoiseStatusLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 2 { return true }
        // Skip mobile status bar times (e.g., "09:41", "9:41 AM", "5G 100%")
        if trimmed.wholeMatch(of: /^\d{1,2}:\d{2}(?:\s*[APap][Mm])?$/) != nil { return true }
        if trimmed.wholeMatch(of: /^(?:5G|4G|LTE|Wi-?Fi|\d{1,3}%|\s)+$/) != nil { return true }
        return false
    }

    static func cleanTitle(_ raw: String) -> String {
        let stripped = raw
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”„`#*-•")))
        return collapseWhitespace(stripped)
    }

    static func cleanInlineField(_ raw: String, maxLength: Int) -> String {
        let cleaned = collapseWhitespace(
            raw.components(separatedBy: CharacterSet(charactersIn: "/\\:#^[]|?*\"<>\r\n\t")).joined(separator: " ")
        )
        return truncateOnWordBoundary(cleaned, maxLength: maxLength)
    }

    static func collapseWhitespace(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func truncateOnWordBoundary(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        let prefix = String(text.prefix(maxLength))
        if let lastSpace = prefix.lastIndex(of: " "), prefix.distance(from: prefix.startIndex, to: lastSpace) >= maxLength / 2 {
            return String(prefix[..<lastSpace]).trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        }
        return prefix.trimmingCharacters(in: .whitespaces)
    }

    static func normalizeTags(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entry in raw {
            let cleaned = entry
                .lowercased()
                .replacingOccurrences(of: "#", with: "")
                .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-")).inverted)
                .joined()
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { continue }
            result.append(cleaned)
            if result.count == 4 { break }
        }
        return result
    }

    static func inferReferenceTags(from ocrText: String) -> [String] {
        let lower = ocrText.lowercased()
        let rules: [(tag: String, keywords: [String])] = [
            ("receipt", ["quittung", "kassenbon", "receipt", "subtotal", "mwst", "total"]),
            ("invoice", ["rechnung", "invoice", "iban", "zahlungsziel"]),
            ("recipe", ["zutaten", "ingredients", "tbsp", "teaspoon", "minuten", "bake", "oven"]),
            ("travel", ["flight", "flug", "boarding", "gate", "hotel", "booking", "bahn", "ticket", "seat"]),
            ("book", ["isbn", "chapter", "kapitel", "author", "verlag", "page "]),
            ("code", ["func ", "import ", "const ", "return ", "http://", "https://", "github.com", "swift", "python"]),
            ("wifi", ["wi-fi", "wifi", "wlan", "ssid", "passwort", "password"]),
            ("event", ["uhr", "pm", "am", "veranstaltung", "calendar", "termin", "einladung"]),
            ("quote", ["“", "„", "— "])
        ]
        var tags: [String] = []
        for rule in rules where rule.keywords.contains(where: { lower.contains($0) }) {
            tags.append(rule.tag)
            if tags.count == 3 { break }
        }
        if !tags.contains("reference") {
            tags.append("reference")
        }
        return Array(tags.prefix(4))
    }

    static func normalizedISODate(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.wholeMatch(of: /^(\d{4})-(\d{2})-(\d{2})$/),
              let year = Int(match.1), let month = Int(match.2), let day = Int(match.3),
              isValidCalendarDate(year: year, month: month, day: day) else { return nil }
        return trimmed
    }

    static func isValidCalendarDate(year: Int, month: Int, day: Int) -> Bool {
        guard (1990...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else { return false }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        let calendar = Calendar(identifier: .gregorian)
        guard let date = calendar.date(from: components) else { return false }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        return check.year == year && check.month == month && check.day == day
    }

    static func extractFirstDate(from text: String) -> String? {
        // 1. ISO YYYY-MM-DD
        for match in text.matches(of: /\b(20\d{2}|19\d{2})-(\d{2})-(\d{2})\b/) {
            if let y = Int(match.1), let m = Int(match.2), let d = Int(match.3),
               isValidCalendarDate(year: y, month: m, day: d) {
                return String(format: "%04d-%02d-%02d", y, m, d)
            }
        }
        // 2. German / European DD.MM.YYYY
        for match in text.matches(of: /\b(\d{1,2})\.(\d{1,2})\.(20\d{2}|19\d{2})\b/) {
            if let d = Int(match.1), let m = Int(match.2), let y = Int(match.3),
               isValidCalendarDate(year: y, month: m, day: d) {
                return String(format: "%04d-%02d-%02d", y, m, d)
            }
        }
        // 3. Named month formats: "14. März 2026" or "14 March 2026" or "March 14, 2026"
        let months: [String: Int] = [
            "januar": 1, "january": 1, "jan": 1,
            "februar": 2, "february": 2, "feb": 2,
            "märz": 3, "maerz": 3, "march": 3, "mrz": 3, "mar": 3,
            "april": 4, "apr": 4,
            "mai": 5, "may": 5,
            "juni": 6, "june": 6, "jun": 6,
            "juli": 7, "july": 7, "jul": 7,
            "august": 8, "aug": 8,
            "september": 9, "sep": 9, "sept": 9,
            "oktober": 10, "october": 10, "okt": 10, "oct": 10,
            "november": 11, "nov": 11,
            "dezember": 12, "december": 12, "dez": 12, "dec": 12
        ]
        for match in text.matches(of: /\b(\d{1,2})\.?\s+([A-Za-zÄÖÜäöüß]{3,12})\s+(20\d{2}|19\d{2})\b/) {
            if let d = Int(match.1), let m = months[match.2.lowercased()], let y = Int(match.3),
               isValidCalendarDate(year: y, month: m, day: d) {
                return String(format: "%04d-%02d-%02d", y, m, d)
            }
        }
        for match in text.matches(of: /\b([A-Za-zÄÖÜäöüß]{3,12})\s+(\d{1,2}),?\s+(20\d{2}|19\d{2})\b/) {
            if let m = months[match.1.lowercased()], let d = Int(match.2), let y = Int(match.3),
               isValidCalendarDate(year: y, month: m, day: d) {
                return String(format: "%04d-%02d-%02d", y, m, d)
            }
        }
        return nil
    }

    static func normalizeDocumentFolder(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let exact = allowedDocumentFolders.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return exact
        }
        // The model can add a year, or name the area alone or with its folder in the vault.
        return allowedDocumentFolders.first(where: { trimmed.localizedCaseInsensitiveContains($0) })
            ?? allowedDocumentFolders.first(where: { folder in
                trimmed.split(separator: "/").contains { $0.caseInsensitiveCompare((folder as NSString).lastPathComponent) == .orderedSame }
            })
    }

    /// Papers of an employer stay in the vault, and `~/Documents` uploads at once. So clear words decide before the model does.
    static func employerFolder(for text: String) -> String? {
        let lower = text.lowercased()
        let words = ["arbeitsvertrag", "lohnabrechnung", "gehaltsabrechnung", "entgeltabrechnung", "arbeitszeugnis", "employment contract", "payslip"]
        return words.contains(where: lower.contains) ? FilingReview.folder(forArea: "Work") : nil
    }

    static func inferDocumentFolder(from ocrText: String) -> String {
        if let employer = employerFolder(for: ocrText) { return employer }
        let lower = ocrText.lowercased()
        let tokens = Set(lower.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let rules: [(folder: String, keywords: [String])] = [
            ("Identity", ["personalausweis", "reisepass", "passport", "geburtsurkunde", "meldebescheinigung", "führerschein", "steuer-id", "identifikationsnummer"]),
            (FilingReview.folder(forArea: "Finance"), ["rechnung", "invoice", "kontoauszug", "steuer", "finanzamt", "lohnsteuer", "versicherung", "insurance", "sparkasse", "volksbank", "paypal", "quittung", "receipt", "überweisung", "iban", "mwst", "depot", "mahnung"]),
            (FilingReview.folder(forArea: "Contracts"), ["vertrag", "contract", "kündigung", "vereinbarung", "mobilfunk", "telekom", "vodafone", "laufzeit", "abonnement", "vertragsbestätigung", "kundennummer", "tarif"]),
            (FilingReview.folder(forArea: "Housing"), ["miete", "mietvertrag", "wohnung", "vermieter", "nebenkosten", "strom", "zählerstand", "hausrat", "rundfunk", "wohnungsgeberbestätigung", "kaution", "heizkosten"]),
            (FilingReview.folder(forArea: "Health"), ["arzt", "praxis", "befund", "rezept", "krankenhaus", "attest", "arbeitsunfähigkeit", "zahnarzt", "labor", "diagnose", "krankenkasse", "techniker", "barmer", "patient"]),
            (FilingReview.folder(forArea: "Work"), ["arbeitsvertrag", "gehalt", "lohnabrechnung", "entgeltabrechnung", "bewerbung", "lebenslauf", "zeugnis", "arbeitgeber", "employment"]),
            (FilingReview.folder(forArea: "Education"), ["hochschule", "universität", "university", "semester", "immatrikulation", "klausur", "vorlesung", "transcript", "notenspiegel", "bachelor", "studiengang", "prüfung"]),
            (FilingReview.folder(forArea: "Travel"), ["flug", "flight", "boarding", "bahn", "fernverkehr", "ticket", "fahrkarte", "buchung", "booking", "hotel", "airbnb", "itinerary", "lufthansa", "bahncard"]),
            ("Library", ["handbuch", "manual", "whitepaper", "arxiv", "documentation", "datasheet", "abstract", "proceedings", "tutorial", "preprint"])
        ]

        var bestFolder = "Inbox"
        var bestScore = 0
        for rule in rules {
            let hits = rule.keywords.count { keyword in
                tokens.contains(keyword) || (keyword.count >= 6 && lower.contains(keyword))
            }
            if hits > bestScore {
                bestScore = hits
                bestFolder = rule.folder
            }
        }
        return bestScore >= 1 ? bestFolder : "Inbox"
    }

    static func inferDocumentLabel(from ocrText: String) -> String? {
        let lower = ocrText.lowercased()
        let labels: [(String, [String])] = [
            ("Rechnung", ["rechnung", "rechnungsnummer"]),
            ("Invoice", ["invoice", "invoice number"]),
            ("Kontoauszug", ["kontoauszug"]),
            ("Steuerbescheid", ["steuerbescheid", "einkommensteuer"]),
            ("Lohnabrechnung", ["lohnabrechnung", "entgeltabrechnung"]),
            ("Mietvertrag", ["mietvertrag"]),
            ("Vertrag", ["arbeitsvertrag", "vertragsbestätigung", "vertrag"]),
            ("Kündigung", ["kündigungsbestätigung", "kündigung"]),
            ("Befund", ["arztbrief", "laborbefund", "befund"]),
            ("Bescheinigung", ["immatrikulationsbescheinigung", "meldebescheinigung", "bescheinigung"]),
            ("Buchung", ["buchungsbestätigung", "boarding pass", "fahrkarte", "booking confirmation"]),
            ("Quittung", ["quittung", "kassenbon", "receipt"])
        ]
        for (label, terms) in labels where terms.contains(where: { lower.contains($0) }) {
            return label
        }
        return nil
    }

    static func extractCounterparty(from lines: [String]) -> String? {
        let orgMarkers = [
            "gmbh", "ag", "kg", "ohg", "e.v.", "e. v.", "inc", "ltd", "llc", "se", "mbh",
            "bank", "sparkasse", "volksbank", "telekom", "vodafone", "finanzamt", "versicherung",
            "krankenkasse", "techniker", "barmer", "aok", "universität", "hochschule", "klinik",
            "praxis", "bahn", "lufthansa", "stadtwerke", "rundfunk", "allianz", "huk"
        ]
        let headerWindow = Array(lines.prefix(10))
        for line in headerWindow {
            let lower = line.lowercased()
            if orgMarkers.contains(where: { lower.contains($0) }) {
                let candidate = cleanInlineField(line, maxLength: 44)
                if candidate.count >= 3, candidate.count <= 44, !looksLikeOnlyDateOrNumber(candidate) {
                    return candidate
                }
            }
        }
        for line in headerWindow.prefix(4) {
            let candidate = cleanInlineField(line, maxLength: 40)
            guard candidate.count >= 3, candidate.count <= 40,
                  !looksLikeOnlyDateOrNumber(candidate),
                  !candidate.lowercased().hasPrefix("seite "),
                  !candidate.lowercased().hasPrefix("page "),
                  !candidate.lowercased().hasPrefix("datum") else { continue }
            return candidate
        }
        return nil
    }

    static func looksLikeOnlyDateOrNumber(_ text: String) -> Bool {
        !text.contains(where: \.isLetter)
    }

    static func isGenericScanStem(_ stem: String) -> Bool {
        let lower = stem.lowercased()
        let genericPrefixes = ["scan", "img", "doc", "document", "untitled", "adobe scan", "camscanner", "pages"]
        return genericPrefixes.contains(where: { lower == $0 || lower.hasPrefix("\($0) ") || lower.hasPrefix("\($0)_") })
    }

    static func sanitizePDFFilename(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withoutExt = trimmed.lowercased().hasSuffix(".pdf")
            ? String(trimmed.dropLast(4))
            : trimmed
        let safeStem = cleanInlineField(withoutExt, maxLength: 96)
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !safeStem.isEmpty else { return nil }
        return "\(safeStem).pdf"
    }
}
