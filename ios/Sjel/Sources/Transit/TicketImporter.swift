import Foundation
import PDFKit
import SjelKit
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

enum TicketParser {
    private static let berlinTZ = TimeZone(identifier: "Europe/Berlin") ?? .current

    static func parsePDF(data: Data) -> [ParsedTicketLeg] {
        guard let doc = PDFDocument(data: data), let text = doc.string, !text.isEmpty else { return [] }
        return parseText(text)
    }

    static func parseText(_ raw: String) -> [ParsedTicketLeg] {
        if raw.contains("BEGIN:VEVENT") {
            let icsLegs = parseICS(raw)
            if !icsLegs.isEmpty { return icsLegs }
        }
        let ref = firstMatch(#"(?:Auftragsnummer|Buchungscode|Order(?:\s+number)?|Booking\s*(?:ref|code))[:\s#]+([A-Z0-9]{5,12})"#, in: raw)?.uppercased() ?? ""
        let seat: String = {
            guard let m = matchGroups(#"(?:Wagen|Coach)\s*(\d+)[^0-9A-Za-z]{1,6}(?:Platz|Seat)\s*(\d+[A-Za-z]?)"#, in: raw),
                  m.count >= 2 else { return "" }
            return "Coach \(m[0]) Seat \(m[1])"
        }()
        let fare = firstMatch(#"\b(Super\s*Sparpreis|Sparpreis|Flexpreis(?:\s*Plus)?|Deutschland-?Ticket)\b"#, in: raw) ?? ""

        guard let (year, month, day) = extractDate(raw) else { return [] }

        var legs: [ParsedTicketLeg] = []
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            // A PDF can join several lines of the ticket into one. Each train then reaches to the next one.
            let parts = trains(in: trimmed)
            let found = parts.compactMap { leg(in: $0, on: (year, month, day), ref: ref, seat: seat, fare: fare) }
            legs += found.isEmpty ? [leg(in: trimmed, on: (year, month, day), ref: ref, seat: seat, fare: fare)].compactMap { $0 } : found
        }
        if !legs.isEmpty { return legs }

        // Fallback: multi-line DB confirmation block
        if let train = extractTrain(raw),
           let (origin, dest) = extractRoutePair(raw) {
            let times = allMatches(#"\b(\d{1,2}):(\d{2})\b"#, in: raw)
            if times.count >= 2,
               let (depISO, arrISO) = buildISOPair(year: year, month: month, day: day, dep: times[0], arr: times[1]) {
                legs.append(ParsedTicketLeg(code: train, origin: origin, destination: dest, departsISO: depISO, arrivesISO: arrISO, bookingRef: ref, coachSeat: seat, fareType: fare))
            }
        }
        return legs
    }

    /// The text from each train number to the next one.
    private static func trains(in line: String) -> [String] {
        let starts = line.matches(of: /\b(?:ICE|IC|EC|ECE|RJX|RJ|TGV|NJ|EN|RE|RB|MEX|S)\s*[0-9]{1,5}\b/).map(\.range.lowerBound)
        return zip(starts, starts.dropFirst() + [line.endIndex]).map { String(line[$0..<$1]) }
    }

    /// The leg of a text with one train, two times and a route. What follows the second time does not belong to the route,
    /// unless the route is not complete before it.
    private static func leg(in text: String, on day: (Int, Int, Int), ref: String, seat: String, fare: String) -> ParsedTicketLeg? {
        let clocks = text.matches(of: /\b\d{1,2}:\d{2}\b/)
        guard let train = extractTrain(text), clocks.count >= 2 else { return nil }
        let times = clocks.prefix(2).map { $0.output.split(separator: ":").map(String.init) }
        func withoutTimes(_ text: String) -> String { text.replacing(/\b\d{1,2}:\d{2}\b/, with: "") }
        guard let (origin, destination) = extractRoutePair(withoutTimes(String(text[..<clocks[1].range.upperBound]))) ?? extractRoutePair(withoutTimes(text)),
              let (departs, arrives) = buildISOPair(year: day.0, month: day.1, day: day.2, dep: times[0], arr: times[1]) else { return nil }
        return ParsedTicketLeg(code: train, origin: origin, destination: destination, departsISO: departs, arrivesISO: arrives, bookingRef: ref, coachSeat: seat, fareType: fare)
    }

    static func parseICS(_ raw: String) -> [ParsedTicketLeg] {
        let unfolded = raw.replacingOccurrences(of: #"\r?\n[ \t]"#, with: "", options: .regularExpression)
        let blocks = unfolded.components(separatedBy: "BEGIN:VEVENT").dropFirst()
        var legs: [ParsedTicketLeg] = []
        for block in blocks {
            guard let body = block.components(separatedBy: "END:VEVENT").first else { continue }
            var props: [String: String] = [:]
            for line in body.components(separatedBy: .newlines) {
                guard let idx = line.firstIndex(of: ":") else { continue }
                let key = String(line[..<idx]).components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces).uppercased() ?? ""
                let val = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\,", with: ",")
                props[key] = val
            }
            let summary = props["SUMMARY"] ?? ""
            let desc = props["DESCRIPTION"] ?? ""
            let blob = "\(summary)\n\(desc)"
            guard let train = extractTrain(blob),
                  let (depDate, depISO) = parseICSDate(props["DTSTART"] ?? ""),
                  let (arrDate, arrISO) = parseICSDate(props["DTEND"] ?? ""),
                  arrDate > depDate,
                  let (origin, dest) = extractRoutePair(summary) ?? extractRoutePair(desc) else { continue }
            let ref = firstMatch(#"(?:Auftragsnummer|Buchungscode|Order(?:\s+number)?|Booking\s*(?:ref|code))[:\s#]+([A-Z0-9]{5,12})"#, in: blob)?.uppercased() ?? ""
            let seat: String = {
                guard let m = matchGroups(#"(?:Wagen|Coach)\s*(\d+)[^0-9A-Za-z]{1,6}(?:Platz|Seat)\s*(\d+[A-Za-z]?)"#, in: blob),
                      m.count >= 2 else { return "" }
                return "Coach \(m[0]) Seat \(m[1])"
            }()
            let fare = firstMatch(#"\b(Super\s*Sparpreis|Sparpreis|Flexpreis(?:\s*Plus)?|Deutschland-?Ticket)\b"#, in: blob) ?? ""
            legs.append(ParsedTicketLeg(code: train, origin: origin, destination: dest, departsISO: depISO, arrivesISO: arrISO, bookingRef: ref, coachSeat: seat, fareType: fare))
        }
        return legs
    }

    // MARK: - Regex Helpers

    private static func extractTrain(_ text: String) -> String? {
        guard let m = matchGroups(#"\b(ICE|IC|EC|ECE|RJX|RJ|TGV|NJ|EN|RE|RB|MEX|S)\s*([0-9]{1,5})\b"#, in: text),
              m.count >= 2 else { return nil }
        return "\(m[0]) \(m[1])"
    }

    private static func extractDate(_ text: String) -> (Int, Int, Int)? {
        if let m = matchGroups(#"\b(\d{2})\.(\d{2})\.(\d{4})\b"#, in: text), m.count >= 3,
           let d = Int(m[0]), let mo = Int(m[1]), let y = Int(m[2]) {
            return (y, mo, d)
        }
        if let m = matchGroups(#"\b(\d{4})-(\d{2})-(\d{2})\b"#, in: text), m.count >= 3,
           let y = Int(m[0]), let mo = Int(m[1]), let d = Int(m[2]) {
            return (y, mo, d)
        }
        return nil
    }

    private static func extractRoutePair(_ text: String) -> (String, String)? {
        let cleaned = text.replacingOccurrences(of: #"\b(ICE|IC|EC|ECE|RE|RB|S)\s*\d+\b[:\s-]*"#, with: "", options: .regularExpression)
        for sep in ["→", "->", " nach ", " to ", " - "] {
            if let range = cleaned.range(of: sep) {
                let leftRaw = String(cleaned[..<range.lowerBound])
                let rightRaw = String(cleaned[range.upperBound...])
                let trimChars = CharacterSet(charactersIn: " -|,:()[]\t\r\n")
                let left = (leftRaw.components(separatedBy: "|").last ?? leftRaw).trimmingCharacters(in: trimChars)
                let rightLine = rightRaw.components(separatedBy: .newlines).first ?? rightRaw
                let right = (rightLine.components(separatedBy: "|").first ?? rightLine)
                    .replacingOccurrences(of: #"\s*\(.*$"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: trimChars)
                if !left.isEmpty && !right.isEmpty && left.count <= 60 && right.count <= 60 {
                    return (left, right)
                }
            }
        }
        return nil
    }

    private static func buildISOPair(year: Int, month: Int, day: Int, dep: [String], arr: [String]) -> (String, String)? {
        guard dep.count >= 2, arr.count >= 2,
              let dh = Int(dep[0]), let dm = Int(dep[1]),
              let ah = Int(arr[0]), let am = Int(arr[1]) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = berlinTZ
        guard let depDate = cal.date(from: DateComponents(timeZone: berlinTZ, year: year, month: month, day: day, hour: dh, minute: dm)),
              var arrDate = cal.date(from: DateComponents(timeZone: berlinTZ, year: year, month: month, day: day, hour: ah, minute: am)) else { return nil }
        if arrDate <= depDate {
            arrDate = cal.date(byAdding: .day, value: 1, to: arrDate) ?? arrDate.addingTimeInterval(24 * 3600)
        }
        let iso = ISO8601DateFormatter()
        iso.timeZone = berlinTZ
        iso.formatOptions = [.withInternetDateTime]
        return (iso.string(from: depDate), iso.string(from: arrDate))
    }

    private static func parseICSDate(_ raw: String) -> (Date, String)? {
        let value = raw.components(separatedBy: ":").last?.trimmingCharacters(in: .whitespaces) ?? raw
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        let iso = ISO8601DateFormatter()
        iso.timeZone = berlinTZ
        iso.formatOptions = [.withInternetDateTime]
        if value.hasSuffix("Z") {
            df.timeZone = TimeZone(secondsFromGMT: 0)
            df.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            if let d = df.date(from: value) { return (d, iso.string(from: d)) }
        } else {
            df.timeZone = berlinTZ
            for fmt in ["yyyyMMdd'T'HHmmss", "yyyyMMdd'T'HHmm"] {
                df.dateFormat = fmt
                if let d = df.date(from: value) { return (d, iso.string(from: d)) }
            }
        }
        return nil
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        matchGroups(pattern, in: text)?.first
    }

    private static let regexCache = Mutex<[String: NSRegularExpression]>([:])

    private static func cachedRegex(_ pattern: String, options: NSRegularExpression.Options) -> NSRegularExpression? {
        let key = "\(options.rawValue)|\(pattern)"
        if let hit = regexCache.withLock({ $0[key] }) { return hit }
        guard let compiled = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        regexCache.withLock { $0[key] = compiled }
        return compiled
    }

    private static func matchGroups(_ pattern: String, in text: String) -> [String]? {
        guard let regex = cachedRegex(pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).compactMap { idx in
            guard let r = Range(match.range(at: idx), in: text) else { return nil }
            return String(text[r])
        }
    }

    private static func allMatches(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = cachedRegex(pattern, options: []) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (1..<match.numberOfRanges).compactMap { idx in
                guard let r = Range(match.range(at: idx), in: text) else { return nil }
                return String(text[r])
            }
        }
    }
}

struct TicketImportSheet: View {
    @Environment(Vault.self) var vault
    @Environment(\.dismiss) private var dismiss
    /// A file opened from outside the app, for example a boarding pass shared from Mail or Wallet.
    var initialFile: URL? = nil
    /// Gets a sentence that says what happened.
    let onSaved: (String) -> Void
    private let store = Vault.tickets

    @State private var pastedText = ""
    @State private var tripTitle = ""
    @State private var parsedLegs: [ParsedTicketLeg] = []
    @State private var pdfData: Data?
    @State private var pdfFilename: String?
    @State private var showingFilePicker = false
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var passData: Data?
    @State private var passInfo: BoardingPass.Info?
    /// Legs whose times the source did not give. They get date pickers.
    @State private var legsNeedingTimes: Set<Int> = []
    @State private var choice = Ticket.Choice.automatic
    /// Nil until the homelab answers.
    @State private var bookingTrips: [BookingTrip]?
    @State private var askedForTrips = false

    var body: some View {
        NavigationStack {
            SjelForm(hour: TodayClock.hour) {
                Section("Import Source") {
                    Button {
                        showingFilePicker = true
                    } label: {
                        Label(pdfFilename ?? "Choose ticket PDF, .ics or boarding pass", systemImage: "doc.badge.plus")
                    }
                    Button {
                        if let clip = UIPasteboard.general.string {
                            pastedText = clip
                            parseCurrentText()
                        }
                    } label: {
                        Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
                    }
                    TextEditor(text: $pastedText)
                        .frame(minHeight: 90)
                        .font(.caption.monospaced())
                        .onChange(of: pastedText) { _, _ in parseCurrentText() }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).font(.caption).foregroundStyle(.red)
                    }
                }

                if !parsedLegs.isEmpty {
                    Section {
                        Picker("Trip", selection: $choice) {
                            Text("Automatic").tag(Ticket.Choice.automatic)
                            ForEach(nearbyTrips) { Text($0.title).tag(Ticket.Choice.trip($0.id)) }
                            Text("New Trip").tag(Ticket.Choice.new)
                        }
                        if makesTrip { TextField("Name of the new trip", text: $tripTitle) }
                    } header: { Text("Trip") } footer: { Text(tripHint) }
                    Section("Detected Legs (\(parsedLegs.count))") {
                        ForEach(Array(parsedLegs.enumerated()), id: \.offset) { index, leg in
                            VStack(alignment: .leading, spacing: 3) {
                                Label("\(leg.code) · \(leg.origin) → \(leg.destination)", systemImage: leg.mode.systemImage)
                                    .font(.subheadline.weight(.semibold))
                                if legsNeedingTimes.contains(index) {
                                    DatePicker("Departs", selection: timeBinding(index, arrival: false))
                                        .font(.caption)
                                    DatePicker("Arrives", selection: timeBinding(index, arrival: true))
                                        .font(.caption)
                                }
                                if let time = leg.timeText { Text(time).font(.caption).foregroundStyle(.secondary) }
                                if !leg.bookingRef.isEmpty || !leg.coachSeat.isEmpty {
                                    Text([leg.bookingRef.isEmpty ? nil : "Ref \(leg.bookingRef)", leg.coachSeat.isEmpty ? nil : leg.coachSeat, leg.fareType.isEmpty ? nil : leg.fareType].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption2)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Import Ticket")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(isSaving || parsedLegs.isEmpty || !parsedLegs.allSatisfy(\.hasSchedule))
                }
            }
            .fileImporter(isPresented: $showingFilePicker, allowedContentTypes: [.pdf, .calendarEvent, .plainText, BoardingPass.contentType]) { result in
                handleFilePick(result)
            }
            .onAppear {
                if let initialFile { handleFilePick(.success(initialFile)) }
            }
            .task {
                bookingTrips = await store?.trips()
                askedForTrips = true
            }
        }
    }

    /// The first and the last day of the ticket, such as `2027-02-12`.
    private var days: (first: String, last: String)? {
        let all = parsedLegs.map { String($0.departsISO.prefix(10)) }.filter { !$0.isEmpty }
        return all.min().flatMap { first in all.max().map { (first, $0) } }
    }

    /// The trip that the homelab chooses, by the rule of `web/src/lib/server/trips/tickets.ts`: the shortest one that has all days.
    private var fittingTrip: BookingTrip? { days.flatMap { TicketDays.fitting($0.first, $0.last, in: bookingTrips ?? []) } }
    /// Those that the ticket could belong to, also when they have to grow by some days.
    private var nearbyTrips: [BookingTrip] { days.map { TicketDays.nearby($0.first, $0.last, in: bookingTrips ?? []) } ?? [] }

    private var makesTrip: Bool { choice == .new || (choice == .automatic && fittingTrip == nil) }

    private var tripHint: String {
        switch choice {
        case .new: return "The ticket makes a new trip."
        case .trip(let id):
            guard let days, let trip = bookingTrips?.first(where: { $0.id == id }) else { return "" }
            return trip.contains(days.first) && trip.contains(days.last) ? trip.dates : "\(trip.dates). The trip grows by the days of the ticket."
        case .automatic:
            if let fittingTrip { return "Goes into \(fittingTrip.title), \(fittingTrip.dates)." }
            if bookingTrips != nil { return "No trip has these days, so the ticket makes a new one." }
            return askedForTrips ? "The homelab does not answer. The ticket waits on this iPhone and then goes into the trip with these days, or makes a new one." : "Looking for the trip with these days…"
        }
    }

    private func parseCurrentText() {
        errorMessage = nil
        pdfData = nil
        pdfFilename = nil
        passData = nil
        passInfo = nil
        legsNeedingTimes = []
        parsedLegs = TicketParser.parseText(pastedText)
        if tripTitle.isEmpty, let first = parsedLegs.first {
            tripTitle = first.destination
        }
    }

    private func handleFilePick(_ result: Result<URL, Error>) {
        errorMessage = nil
        guard case .success(let url) = result else { return }
        // Files opened from another app are already copied into the inbox and need no scope.
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        passData = nil
        passInfo = nil
        legsNeedingTimes = []
        do {
            let data = try Data(contentsOf: url)
            if url.pathExtension.lowercased() == "pkpass" {
                let info = try BoardingPass.parse(pkpass: data)
                pdfData = nil
                pdfFilename = url.lastPathComponent
                passData = data
                passInfo = info
                parsedLegs = [info.leg]
                legsNeedingTimes = info.leg.hasSchedule ? [] : [0]
            } else if url.pathExtension.lowercased() == "pdf" {
                pdfData = data
                pdfFilename = url.lastPathComponent
                parsedLegs = TicketParser.parsePDF(data: data)
            } else if let text = String(data: data, encoding: .utf8) {
                pdfData = nil
                pdfFilename = nil
                pastedText = text
                parsedLegs = TicketParser.parseText(text)
            }
            if parsedLegs.isEmpty {
                errorMessage = "No legs recognized in \(url.lastPathComponent). You can also paste the booking text."
            } else if tripTitle.isEmpty, let first = parsedLegs.first {
                tripTitle = first.destination
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func timeBinding(_ index: Int, arrival: Bool) -> Binding<Date> {
        Binding {
            guard parsedLegs.indices.contains(index) else { return Date() }
            let leg = parsedLegs[index]
            let departs = TripDate.parse(leg.departsISO) ?? Date()
            return arrival ? (TripDate.parse(leg.arrivesISO) ?? departs.addingTimeInterval(2 * 3600)) : departs
        } set: { date in
            guard parsedLegs.indices.contains(index) else { return }
            if arrival {
                parsedLegs[index].arrivesISO = TripDate.string(date)
            } else {
                parsedLegs[index].departsISO = TripDate.string(date)
            }
        }
    }

    private func save() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            if let passData, var passInfo, let leg = parsedLegs.first {
                passInfo.scheduledDeparture = leg.departsISO
                try BoardingPassStore.save(passData, info: passInfo)
            }
            onSaved(try await TicketImport.save(title: tripTitle, choice: choice, legs: parsedLegs, pdf: pdfData.map { ($0, pdfFilename) }, vault: vault, store: store))
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

extension BoardingPass.Info {
    var leg: ParsedTicketLeg {
        ParsedTicketLeg(
            mode: .flight,
            code: flightCode,
            origin: origin,
            destination: destination,
            departsISO: scheduledDeparture ?? "",
            arrivesISO: scheduledArrival ?? "",
            bookingRef: bookingRef ?? "",
            coachSeat: seat.map { "Seat \($0)" } ?? ""
        )
    }
}
