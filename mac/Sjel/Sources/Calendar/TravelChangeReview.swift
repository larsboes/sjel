import Foundation

enum TravelChangeReview {
    enum Mode: String, CaseIterable, Sendable {
        case flight
        case train

        var header: String {
            switch self {
            case .flight: "| Flight | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |"
            case .train: "| Train | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |"
            }
        }

        var systemImage: String {
            self == .flight ? "airplane" : "tram.fill"
        }

        var numberNoun: String {
            self == .flight ? "flight number" : "train number"
        }

        var numberAdjective: String {
            self == .flight ? "flight-number" : "train-number"
        }

        var capitalizedNumberNoun: String {
            self == .flight ? "Flight number" : "Train number"
        }
    }

    enum Status: String, Sendable {
        case present = "Already on Calendar"
        case missing = "Missing"
        case review = "Needs Review"
        case superseded = "Possibly Superseded"
    }

    struct Row: Identifiable, Sendable {
        let id: String
        let mode: Mode
        let title: String
        let status: Status
        let detail: String
        let flightToCheck: String?

        init(id: String, mode: Mode = .flight, title: String, status: Status, detail: String, flightToCheck: String?) {
            self.id = id
            self.mode = mode
            self.title = title
            self.status = status
            self.detail = detail
            self.flightToCheck = flightToCheck
        }

        var serviceToCheck: String? { flightToCheck }

        var googleCalendarURL: URL? {
            guard status != .present, let flightToCheck,
                  let code = TravelChangeReview.serviceNumber(flightToCheck, mode: mode)
            else { return nil }
            var url = URLComponents()
            url.scheme = "https"
            url.host = "calendar.google.com"
            url.path = "/calendar/u/0/r/search"
            url.queryItems = [URLQueryItem(name: "q", value: code)]
            return url.url
        }
    }

    private struct Leg {
        let mode: Mode
        let number: String
        let origin: String
        let destination: String
        let departureLocal: String
        let start: Date
        let end: Date
        let offset: TimeZone
        let replaced: String?
    }

    static func compare(markdown: String, source: String, calendarEvents: [ReviewEvent], range: Range<Date>) -> [Row] {
        guard let legs = parse(markdown) else {
            return [Row(id: source, title: source, status: .review,
                        detail: "The confirmed travel table is invalid or ambiguous.", flightToCheck: nil)]
        }
        return legs.filter { range.contains($0.start) }.flatMap { leg -> [Row] in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = leg.offset
            let sameDepartureDay = calendarEvents.filter {
                !$0.allDay && calendar.isDate($0.start, inSameDayAs: leg.start)
            }
            let matches = sameDepartureDay.filter { contains(leg.number, in: $0.title) }
            let id = "\(source)|\(leg.number)|\(leg.start.timeIntervalSince1970)"
            let name = "\(leg.number) · \(leg.origin) → \(leg.destination) · \(leg.departureLocal)"
            let status: Status
            let explanation: String
            if matches.count == 1, matches[0].start == leg.start, matches[0].end == leg.end {
                status = .present
                explanation = "\(leg.mode.capitalizedNumberNoun) and both times match."
            } else if matches.isEmpty {
                status = .missing
                explanation = "No matching \(leg.mode.numberAdjective) entry on the departure date. Check Calendar before adding."
            } else {
                status = .review
                explanation = "The \(leg.mode.numberNoun) exists, but the times differ or more than one copy exists."
            }
            var rows = [Row(id: id, mode: leg.mode, title: name, status: status, detail: explanation, flightToCheck: leg.number)]
            if let replaced = leg.replaced {
                let stale = sameDepartureDay.filter { contains(replaced, in: $0.title) }
                if !stale.isEmpty {
                    rows.append(Row(id: "\(id)|\(replaced)", mode: leg.mode, title: "\(replaced) → \(leg.number)",
                                    status: .superseded,
                                    detail: "The trip note names \(replaced) as replaced on \(leg.departureLocal.prefix(10)). Still visible in this scan; verify with the provider before removing.",
                                    flightToCheck: replaced))
                }
            }
            return rows
        }
    }

    private static func parse(_ text: String) -> [Leg]? {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var legs: [Leg] = []
        var foundTable = false
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime]
        for mode in Mode.allCases {
            guard let start = lines.firstIndex(of: mode.header) else { continue }
            foundTable = true
            guard lines.filter({ $0 == mode.header }).count == 1, start + 1 < lines.count,
                  let separator = columns(lines[start + 1]),
                  separator.allSatisfy({ $0.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil })
            else { return nil }
            for line in lines.dropFirst(start + 2).prefix(while: { $0.hasPrefix("|") }) {
                guard let columns = columns(line), let code = serviceNumber(columns[0], mode: mode),
                      !columns[1].isEmpty, !columns[2].isEmpty,
                      let (depart, tz) = timestamp(columns[3], formatter: format),
                      let (arrive, _) = timestamp(columns[4], formatter: format), arrive > depart else { return nil }
                let replaces = serviceNumber(columns[5], mode: mode)
                guard (columns[5].isEmpty || replaces != nil), replaces != code else { return nil }
                legs.append(Leg(mode: mode, number: code, origin: columns[1], destination: columns[2],
                                departureLocal: columns[3], start: depart, end: arrive, offset: tz, replaced: replaces))
            }
        }
        if !foundTable { return [] }
        guard !legs.isEmpty else { return nil }
        for leg in legs {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = leg.offset
            guard legs.filter({ $0.mode == leg.mode && $0.number == leg.number && calendar.isDate($0.start, inSameDayAs: leg.start) }).count == 1,
                  !legs.contains(where: { $0.mode == leg.mode && $0.number == leg.replaced && calendar.isDate($0.start, inSameDayAs: leg.start) })
            else { return nil }
        }
        return legs
    }

    private static func columns(_ line: String) -> [String]? {
        guard line.hasPrefix("|"), line.hasSuffix("|") else { return nil }
        let cells = line.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return cells.count == 6 ? cells : nil
    }

    private static func serviceNumber(_ text: String, mode: Mode) -> String? {
        switch mode {
        case .flight: flightNumber(text)
        case .train: trainNumber(text)
        }
    }

    private static func flightNumber(_ text: String) -> String? {
        let normalized = text.uppercased()
        guard normalized.range(of: #"^[A-Z][A-Z0-9] ?[0-9]{1,4}$|^[0-9][A-Z] ?[0-9]{1,4}$"#,
                               options: .regularExpression) != nil else { return nil }
        let parts = normalized.replacingOccurrences(of: " ", with: "")
        return "\(parts.prefix(2)) \(parts.dropFirst(2))"
    }

    private static func trainNumber(_ text: String) -> String? {
        let normalized = text.trimmingCharacters(in: .whitespaces).uppercased()
        guard normalized.range(of: #"^[A-Z]{1,4} ?[0-9]{1,5}$"#,
                               options: .regularExpression) != nil else { return nil }
        let compact = normalized.replacingOccurrences(of: " ", with: "")
        guard let splitIndex = compact.firstIndex(where: \.isNumber) else { return nil }
        return "\(compact[..<splitIndex]) \(compact[splitIndex...])"
    }

    private static func contains(_ code: String, in title: String) -> Bool {
        let parts = code.split(separator: " ")
        guard parts.count == 2 else { return false }
        let pattern = "(?<![A-Z0-9])" + parts[0] + "[ ]?" + parts[1] + "(?![A-Z0-9])"
        return title.uppercased().range(of: String(pattern), options: .regularExpression) != nil
    }

    private static func timestamp(_ text: String, formatter: ISO8601DateFormatter) -> (Date, TimeZone)? {
        guard text.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2})?(Z|[+-][0-9]{2}:[0-9]{2})$"#,
                         options: .regularExpression) != nil else { return nil }
        let zone: TimeZone
        let localText: String
        let isoString: String
        if text.hasSuffix("Z") {
            guard let utc = TimeZone(secondsFromGMT: 0) else { return nil }
            zone = utc
            localText = String(text.dropLast())
            isoString = localText.count == 16 ? localText + ":00Z" : text
        } else {
            let tail = text.suffix(6)
            guard let hours = Int(tail.dropFirst().prefix(2)), let minutes = Int(tail.suffix(2)),
                  hours <= 14, minutes < 60, hours < 14 || minutes == 0,
                  let parsedZone = TimeZone(secondsFromGMT: (tail.first == "-" ? -1 : 1) * (hours * 3_600 + minutes * 60))
            else { return nil }
            zone = parsedZone
            localText = String(text.dropLast(6))
            isoString = localText.count == 16 ? localText + ":00" + tail : text
        }
        guard let date = formatter.date(from: isoString) else { return nil }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.calendar = Calendar(identifier: .gregorian)
        local.timeZone = zone
        local.dateFormat = localText.count == 16 ? "yyyy-MM-dd'T'HH:mm" : "yyyy-MM-dd'T'HH:mm:ss"
        guard local.string(from: date) == localText else { return nil }
        return (date, zone)
    }
}
