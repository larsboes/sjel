import AppIntents
import Foundation
import SjelKit
import UniformTypeIdentifiers

/// Share Sheet / Shortcuts action: pass a DB ticket PDF, .ics file, boarding pass or confirmation
/// text to parse legs on-device and put them into the trip in Sjel.
struct ImportTicketIntent: AppIntent {
    static let title: LocalizedStringResource = "Import Ticket"
    static let description = IntentDescription("Parse a DB ticket PDF, .ics, boarding pass or booking text and save it in the trip in Sjel.")
    static let openAppWhenRun = false

    @Parameter(title: "Ticket File (PDF, ICS or boarding pass)", supportedContentTypes: [.pdf, .calendarEvent, .plainText, UTType(importedAs: "com.apple.pkpass")])
    var file: IntentFile?

    @Parameter(title: "Ticket Text")
    var text: String?

    @Parameter(title: "Trip Title")
    var tripTitle: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        var legs: [ParsedTicketLeg] = []
        var pdfData: Data?
        var pdfName: String?

        if let file {
            let data = file.data
            if file.filename.lowercased().hasSuffix(".pkpass") {
                let info = try BoardingPass.parse(pkpass: data)
                guard info.leg.hasSchedule else {
                    return .result(dialog: "The pass for \(info.flightCode) has no arrival time. Open the pass in Sjel → Transit → Import to add it.")
                }
                try BoardingPassStore.save(data, info: info)
                legs = [info.leg]
            } else if file.filename.lowercased().hasSuffix(".pdf") {
                pdfData = data
                pdfName = file.filename
                legs = TicketParser.parsePDF(data: data)
            } else if let str = String(data: data, encoding: .utf8) {
                legs = TicketParser.parseText(str)
            }
        }
        if legs.isEmpty, let text, !text.isEmpty {
            legs = TicketParser.parseText(text)
        }
        guard !legs.isEmpty else {
            return .result(dialog: "Could not find a leg in that ticket. Open Sjel → Transit to paste or check.")
        }
        let result = try await TicketImport.save(title: tripTitle ?? "", legs: legs, pdf: pdfData.map { ($0, pdfName) }, vault: Vault(), store: Vault.tickets)
        return .result(dialog: "\(legs[0].code), \(legs[0].origin) → \(legs[0].destination). \(result)")
    }
}
