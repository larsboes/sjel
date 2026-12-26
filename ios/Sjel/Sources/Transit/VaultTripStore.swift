import Foundation
import SjelKit

struct ParsedTicketLeg: Identifiable, Sendable, Equatable {
    var id: String { "\(code)|\(origin)|\(destination)|\(departsISO)" }
    var mode: LegMode = .train
    /// Train or flight number, for example `ICE 123` or `ZZ 101`.
    let code: String
    let origin: String
    let destination: String
    var departsISO: String
    var arrivesISO: String
    var bookingRef: String = ""
    var coachSeat: String = ""
    var fareType: String = ""

    var hasSchedule: Bool {
        guard let dep = TripDate.parse(departsISO), let arr = TripDate.parse(arrivesISO) else { return false }
        return arr > dep
    }

    var markdownRow: String {
        let safeOrigin = origin.replacingOccurrences(of: "|", with: "/").trimmingCharacters(in: .whitespaces)
        let safeDest = destination.replacingOccurrences(of: "|", with: "/").trimmingCharacters(in: .whitespaces)
        return "| \(code) | \(safeOrigin) | \(safeDest) | \(departsISO) | \(arrivesISO) |  |"
    }
}

enum VaultTripStore {
    static let tripsFolder = "Atlas/Events/Trips"
    static let tableSep = "| --- | --- | --- | --- | --- | --- |"
    static let liveLogTitle = "## Live log"

    @MainActor
    static func saveImportedLegs(
        vault: Vault,
        tripTitle: String,
        legs: [ParsedTicketLeg],
        pdfData: Data? = nil,
        pdfFilename: String? = nil
    ) async throws -> String {
        guard let first = legs.first, legs.allSatisfy(\.hasSchedule) else {
            throw NSError(domain: "VaultTripStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "No complete legs to save. Each leg needs a departure and a later arrival."])
        }
        let datePrefix = String(first.departsISO.prefix(10))
        let cleanTitle = tripTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: CharacterSet(charactersIn: "/\\:#^[]|?*\"<>"))
            .joined(separator: " ")
        let safeTitle = cleanTitle.isEmpty ? "\(first.origin) to \(first.destination)" : cleanTitle
        let noteName = "\(datePrefix) \(safeTitle).md"
        let noteRel = "\(tripsFolder)/\(noteName)"

        var ticket: (name: String, data: Data)?
        if let pdfData, !pdfData.isEmpty {
            let trainSlug = first.code.replacingOccurrences(of: " ", with: "")
            let base = (pdfFilename?.isEmpty == false ? pdfFilename! : "ticket.pdf")
                .components(separatedBy: CharacterSet(charactersIn: "/\\:#^[]|?*\"<>"))
                .joined(separator: "_")
            ticket = (base.hasPrefix(datePrefix) ? base : "\(datePrefix)-\(trainSlug)-\(base)", pdfData)
        }

        let files = try vault.files
        let newNote = """
        ---
        type: trip
        date: \(datePrefix)
        status: booked
        ---

        # \(safeTitle)

        ## Tickets
        """
        // iCloud can hold a file for seconds, so the main actor does not wait for it.
        try await Task.detached(priority: .userInitiated) { [ticket] in
            let pdfLink = try ticket.map { try storeTicket($0.data, named: $0.name, files: files) } ?? ""
            try files.withAccess { root in
                let url = root.appendingPathComponent(noteRel)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try VaultFiles.coordinatedWrite(to: url) { target in
                    // An unreadable note must fail here, not count as an empty one.
                    let existing = FileManager.default.fileExists(atPath: target.path) ? try String(contentsOf: target, encoding: .utf8) : newNote
                    try mergeMarkdown(existing: existing, legs: legs, pdfLink: pdfLink).write(to: target, atomically: true, encoding: .utf8)
                }
            }
        }.value
        return noteName
    }

    /// Returns the path for the link. A different ticket with the same name keeps its own file.
    private static func storeTicket(_ data: Data, named name: String, files: VaultFiles) throws -> String {
        let folder = "\(tripsFolder)/Tickets", draft = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: draft) }
        try data.write(to: draft, options: .atomic)
        return "\(folder)/\(try files.storeNew(draft, named: name, in: folder, reusingSame: true))"
    }

    static func mergeMarkdown(existing: String, legs: [ParsedTicketLeg], pdfLink: String) -> String {
        var lines = existing.components(separatedBy: .newlines)
        var seen = Set(lines.map { $0.trimmingCharacters(in: .whitespaces) })
        for mode in LegMode.allCases {
            var newRows: [String] = []
            for leg in legs where leg.mode == mode {
                let row = leg.markdownRow
                if seen.insert(row).inserted {
                    newRows.append(row)
                }
            }
            guard !newRows.isEmpty else { continue }
            if let idx = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == mode.header }) {
                var insertAt = idx + 1
                while insertAt < lines.count && lines[insertAt].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    insertAt += 1
                }
                lines.insert(contentsOf: newRows, at: insertAt)
            } else {
                // A new table goes before `## Tickets` when the note has one.
                let block = [mode.sectionTitle, "", mode.header, tableSep] + newRows + [""]
                if let tickets = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## Tickets" }) {
                    lines.insert(contentsOf: block, at: tickets)
                } else {
                    lines.append(contentsOf: [""] + block)
                }
            }
        }

        var bullets: [String] = []
        for leg in legs {
            var parts = [leg.code]
            if !leg.bookingRef.isEmpty { parts.append("Ref `\(leg.bookingRef)`") }
            if !leg.coachSeat.isEmpty { parts.append(leg.coachSeat) }
            if !leg.fareType.isEmpty { parts.append(leg.fareType) }
            if !pdfLink.isEmpty { parts.append("[[\(pdfLink)]]") }
            if parts.count > 1 {
                let b = "- " + parts.joined(separator: " · ")
                if seen.insert(b).inserted {
                    bullets.append(b)
                }
            }
        }
        if !bullets.isEmpty {
            if let idx = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "## Tickets" }) {
                var insertAt = idx + 1
                while insertAt < lines.count && !lines[insertAt].hasPrefix("## ") {
                    insertAt += 1
                }
                lines.insert(contentsOf: bullets, at: insertAt)
            } else {
                lines.append(contentsOf: ["", "## Tickets"] + bullets)
            }
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// Appends one line to the trip note's live log. Trip statistics read this section. A leg without a note writes nothing.
    @MainActor
    static func appendLiveLog(vault: Vault, leg: BookedLeg, line: String) throws {
        guard let note = leg.noteRelativePath else { return }
        try vault.withAccess { root in
            let url = root.appendingPathComponent(note)
            var coordError: NSError?
            var writeError: Error?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &coordError) { target in
                do {
                    let existing = try String(contentsOf: target, encoding: .utf8)
                    try appendingLiveLog(existing, line: line).write(to: target, atomically: true, encoding: .utf8)
                } catch {
                    writeError = error
                }
            }
            if let err = coordError ?? writeError { throw err }
        }
    }

    static func appendingLiveLog(_ markdown: String, line: String) -> String {
        var lines = markdown.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        if let idx = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == liveLogTitle }) {
            var insertAt = idx + 1
            while insertAt < lines.count && !lines[insertAt].hasPrefix("## ") { insertAt += 1 }
            while insertAt > idx + 1 && lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty { insertAt -= 1 }
            lines.insert(line, at: insertAt)
        } else {
            lines.append(contentsOf: ["", liveLogTitle, "", line])
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// One live-log line, for example `- 2027-01-16 · ZZ 101 · HAM → DUB · arrived 09:47, +12 min`.
    static func liveLogLine(leg: BookedLeg, arrivedAt: Date, status: BookedLegLiveStatus?) -> String {
        let delay = Int((arrivedAt.timeIntervalSince(leg.arrives) / 60).rounded())
        var parts = [
            VaultDateFormatters.day.string(from: arrivedAt),
            leg.code,
            "\(leg.origin) → \(leg.destination)",
            "arrived \(VaultDateFormatters.time.string(from: arrivedAt)), \(delay >= 0 ? "+" : "")\(delay) min",
        ]
        if let status, status.isLive {
            parts.append("last live delay +\(status.delayMin) min")
            if let platform = status.platform {
                parts.append("\(leg.mode.platformLabel) \(platform)\(status.platformChanged ? " (changed)" : "")")
            }
            if status.cancelled { parts.append("cancelled") }
        }
        return "- " + parts.joined(separator: " · ")
    }
}
