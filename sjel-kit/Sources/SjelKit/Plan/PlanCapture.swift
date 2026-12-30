import Foundation

/// What a typed or spoken line means: `Call the harbour tomorrow 9:00 #Trip 15 min` is a task with a day, a time, a project and a length.
/// It reads English and German words, follows fixed rules and never guesses: a word that it does not know stays in the title.
/// The screen shows each part that it took, and the owner can put the part back into the title.
public struct PlanCapture: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable, Identifiable {
        case task, idea, note
        public var id: Self { self }
        public var title: String { rawValue.capitalized }
        public var symbol: String {
            switch self {
            case .task: "checkmark.circle"
            case .idea: "lightbulb"
            case .note: "note.text"
            }
        }
    }
    public enum Part: Hashable, Sendable, CaseIterable { case day, time, minutes, project, priority, link }

    public private(set) var title = ""
    public private(set) var day: Date?
    /// Minutes after midnight.
    public private(set) var time: Int?
    public private(set) var minutes: Int?
    public private(set) var project: String?
    public private(set) var priority: PlanTask.Priority?
    public private(set) var link: URL?

    /// - Parameter ignoring: parts that stay words of the title.
    public init(_ text: String, now: Date = .now, calendar: Calendar = .current, ignoring: Set<Part> = []) {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        func take(_ part: Part, _ read: ([String]) -> Bool) {
            guard !ignoring.contains(part) else { return }
            // The longest expression first, so `in 3 days` is not read as `3`.
            for length in stride(from: min(4, words.count), through: 1, by: -1) {
                for start in stride(from: words.count - length, through: 0, by: -1) where read(words[start..<start + length].map(Self.plain)) {
                    words.removeSubrange(start..<start + length)
                    return
                }
            }
        }
        // The case of a link and a project counts, so they come from the words as they are.
        func takeWord<Value>(_ part: Part, _ read: (String) -> Value?) -> Value? {
            guard !ignoring.contains(part), let index = words.firstIndex(where: { read($0) != nil }) else { return nil }
            return read(words.remove(at: index))
        }
        link = takeWord(.link) { word in
            guard let url = URL(string: word), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { return nil }
            return url
        }
        project = takeWord(.project) { $0.hasPrefix("#") && $0.dropFirst().contains(where: \.isLetter) ? String($0.dropFirst()).trimmingCharacters(in: .punctuationCharacters) : nil }
        priority = takeWord(.priority) { $0.hasPrefix("!") ? PlanTask.Priority(rawValue: $0.dropFirst().lowercased()) : nil }

        var minutes: Int?, day: Date?, time: Int?
        take(.minutes) { minutes = Self.length($0); return minutes != nil }
        let today = calendar.startOfDay(for: now)
        func added(_ days: Int) -> Date? { calendar.date(byAdding: .day, value: days, to: today) }
        take(.day) { phrase in
            if let evening = Self.evenings[phrase.joined(separator: " ")] {
                day = today
                if !ignoring.contains(.time) { time = evening }
            } else {
                day = Self.daysAhead(phrase, from: today, calendar).flatMap(added) ?? Self.date(phrase, today: today, calendar)
            }
            return day != nil
        }
        take(.time) { phrase in
            guard let found = Self.clock(phrase) else { return false }
            time = found
            return true
        }
        (self.minutes, self.day, self.time) = (minutes, day, time)
        // A time that has passed means tomorrow.
        if let time, day == nil {
            let parts = calendar.dateComponents([.hour, .minute], from: now)
            self.day = added(time > (parts.hour ?? 0) * 60 + (parts.minute ?? 0) ? 0 : 1)
        }
        title = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,;–-"))
        // Only parts, such as a link alone: the text itself is the name.
        if title.isEmpty { title = link?.host() ?? text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    public var parts: [Part] {
        [day == nil ? nil : .day, time == nil ? nil : .time, minutes == nil ? nil : .minutes, project == nil ? nil : .project,
         priority == nil ? nil : .priority, link == nil ? nil : .link].compactMap(\.self)
    }

    public func label(_ part: Part, now: Date, calendar: Calendar = .current) -> String {
        switch part {
        case .day: day.map { PlanDate.label($0, now: now, calendar) } ?? ""
        case .time: time.map { String(format: "%d:%02d", $0 / 60, $0 % 60) } ?? ""
        case .minutes: minutes.map(sjelDuration) ?? ""
        case .project: project ?? ""
        case .priority: priority?.title ?? ""
        case .link: link?.host() ?? ""
        }
    }

    /// The values of the new record. A task with a time gets an alert then.
    public func values(_ kind: Kind, calendar: Calendar = .current) -> [String: RecordValue] {
        var values: [String: RecordValue] = [:]
        if kind == .idea { values["status"] = "idea" }
        if let day { values["due"] = .text(PlanDate.text(day: day, calendar)) }
        if let day, let time, let moment = calendar.date(bySettingHour: time / 60, minute: time % 60, second: 0, of: day) {
            values["remind_at"] = .text(PlanDate.text(moment: moment, calendar))
        }
        if let minutes { values["minutes"] = .text(String(minutes)) }
        if let project { values["project"] = .text(project) }
        if let priority { values["priority"] = .text(priority.rawValue) }
        if let link { values["url"] = .text(link.absoluteString) }
        return values
    }

    // MARK: Words

    private static func plain(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",;!?()")).replacingOccurrences(of: "ü", with: "ue").replacingOccurrences(of: "ä", with: "ae")
    }

    private static let evenings = ["tonight": 19 * 60, "heute abend": 19 * 60, "this evening": 19 * 60]
    private static let near = ["today": 0, "heute": 0, "tomorrow": 1, "morgen": 1, "uebermorgen": 2, "day after tomorrow": 2, "the day after tomorrow": 2]
    /// 1 is Sunday, as in `Calendar`.
    private static let weekdays: [String: Int] = {
        let names = [["sunday", "sun", "sonntag"], ["monday", "mon", "montag"], ["tuesday", "tue", "dienstag"], ["wednesday", "wed", "mittwoch"],
                     ["thursday", "thu", "donnerstag"], ["friday", "fri", "freitag"], ["saturday", "sat", "samstag", "sonnabend"]]
        return Dictionary(uniqueKeysWithValues: names.enumerated().flatMap { index, words in words.map { ($0, index + 1) } })
    }()
    private static let months: [String: Int] = {
        let names = [["january", "jan", "januar"], ["february", "feb", "februar"], ["march", "mar", "maerz"], ["april", "apr"], ["may", "mai"], ["june", "jun", "juni"],
                     ["july", "jul", "juli"], ["august", "aug"], ["september", "sep", "sept"], ["october", "oct", "oktober", "okt"], ["november", "nov"], ["december", "dec", "dezember", "dez"]]
        return Dictionary(uniqueKeysWithValues: names.enumerated().flatMap { index, words in words.map { ($0, index + 1) } })
    }()

    private static func daysAhead(_ phrase: [String], from today: Date, _ calendar: Calendar) -> Int? {
        if let days = near[phrase.joined(separator: " ")] { return days }
        let leads = ["on", "by", "am", "bis", "next", "naechsten", "this", "diesen", "until"]
        let words = phrase.count == 2 && leads.contains(phrase[0]) ? Array(phrase.dropFirst()) : phrase
        // `sun` and `sat` alone are also words of a title, so a short name needs a word before it.
        if words.count == 1, let weekday = weekdays[words[0]], words.count < phrase.count || words[0].count > 3 {
            let ahead = (weekday - calendar.component(.weekday, from: today) + 7) % 7
            return ahead == 0 ? 7 : ahead
        }
        if phrase.count == 2, ["next", "naechste"].contains(phrase[0]), ["week", "woche"].contains(phrase[1]) {
            return (9 - calendar.component(.weekday, from: today)) % 7 == 0 ? 7 : (9 - calendar.component(.weekday, from: today)) % 7
        }
        guard phrase.count == 3, phrase[0] == "in", let count = Int(phrase[1]), (1...400).contains(count) else { return nil }
        if ["day", "days", "tag", "tagen"].contains(phrase[2]) { return count }
        if ["week", "weeks", "woche", "wochen"].contains(phrase[2]) { return count * 7 }
        return nil
    }

    /// `2027-01-05`, `5.1.`, `5.1.2027`, `5 Jan`, `Jan 5`. Without a year it is the next one.
    private static func date(_ phrase: [String], today: Date, _ calendar: Calendar) -> Date? {
        let leads = ["on", "by", "am", "bis", "until"]
        let words = phrase.count > 1 && leads.contains(phrase[0]) ? Array(phrase.dropFirst()) : phrase
        func next(_ day: Int, _ month: Int, _ year: Int?) -> Date? {
            let first = year ?? calendar.component(.year, from: today)
            for candidate in year == nil ? [first, first + 1] : [first] {
                if let date = PlanDate.day(String(format: "%04d-%02d-%02d", candidate, month, day), calendar), year != nil || date >= today { return date }
            }
            return nil
        }
        if words.count == 1 {
            if let date = PlanDate.day(words[0], calendar) { return date }
            let parts = words[0].split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3, let day = Int(parts[0]), let month = Int(parts[1]), (1...31).contains(day), (1...12).contains(month) else { return nil }
            if parts[2].isEmpty { return next(day, month, nil) }
            return Int(parts[2]).flatMap { next(day, month, $0 < 100 ? 2000 + $0 : $0) }
        }
        guard (2...3).contains(words.count) else { return nil }
        let year = words.count == 3 ? Int(words[2]).flatMap { (2000...2199).contains($0) ? $0 : nil } : nil
        if words.count == 3, year == nil { return nil }
        func number(_ word: String) -> Int? { Int(word.trimmingCharacters(in: CharacterSet(charactersIn: ".thndrs"))).flatMap { (1...31).contains($0) ? $0 : nil } }
        if let day = number(words[0]), let month = months[words[1].trimmingCharacters(in: .punctuationCharacters)] { return next(day, month, year) }
        if let month = months[words[0]], let day = number(words[1]) { return next(day, month, year) }
        return nil
    }

    /// `9:00`, `at 9`, `um 9 uhr`, `9am`. A bare number is no time.
    private static func clock(_ phrase: [String]) -> Int? {
        var words = phrase
        let hasLead = ["at", "um", "@"].contains(words[0])
        if hasLead { words.removeFirst() }
        let hasUhr = words.last == "uhr"
        if hasUhr { words.removeLast() }
        guard words.count == 1 else { return nil }
        var word = words[0], shift: Int?
        for (suffix, hours) in [("am", 0), ("pm", 12)] where word.hasSuffix(suffix) { (word, shift) = (String(word.dropLast(2)), hours) }
        let parts = word.split(separator: ":", omittingEmptySubsequences: false)
        guard let hour = parts.first.flatMap({ Int($0) }), parts.count <= 2, parts.count == 2 || hasLead || hasUhr || shift != nil else { return nil }
        let minute = parts.count == 2 ? parts[1].count == 2 ? Int(parts[1]) : nil : 0
        guard let minute, (0..<60).contains(minute) else { return nil }
        if let shift { return (1...12).contains(hour) ? (hour % 12 + shift) * 60 + minute : nil }
        return (0..<24).contains(hour) ? hour * 60 + minute : nil
    }

    /// `15 min`, `15min`, `2 h`, `1.5 hours`.
    private static func length(_ phrase: [String]) -> Int? {
        let text = phrase.joined()
        guard phrase.count <= 2, let first = text.first, first.isNumber else { return nil }
        let number = text.prefix { $0.isNumber || $0 == "." || $0 == "," }, unit = String(text.dropFirst(number.count))
        guard let value = Double(number.replacing(",", with: ".")), value > 0 else { return nil }
        let factor: Double? = ["min", "mins", "minutes", "minute", "minuten"].contains(unit) ? 1 : ["h", "hr", "hrs", "hour", "hours", "std", "stunde", "stunden"].contains(unit) ? 60 : nil
        return factor.map { Int(value * $0) }.flatMap { (1...1440).contains($0) ? $0 : nil }
    }
}
