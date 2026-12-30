import Foundation

/// What this device knows about the days of the events. The calendar and the suggestions made from it never go to the server.
public struct EventFacts: Equatable, Sendable {
    /// How far ahead the apps read the calendar.
    public static let days = 180

    struct Trip: Equatable, Sendable {
        let title: String
        /// `YYYY-MM-DD` at the place of the trip. An event has its day at the venue, so both compare as text.
        let first, last: String
        let stops: [RoutePoint]
    }
    /// Nil without access to the calendars.
    var calendar: [TodayFeed.Event]?
    /// The first day that `calendar` does not hold.
    var calendarEnds: Date
    var trips: [Trip]
    var homes: [RoutePoint]

    /// - Parameters:
    ///   - calendar: the events of the next `days` days.
    ///   - places: the saved places. The ones of the kind `home` are home, as on the map.
    public init(calendar: [TodayFeed.Event]? = nil, trip: TripPlan? = nil, places: [SharedRecord] = [], now: Date = .now, in local: Calendar = .current) {
        let today = local.startOfDay(for: now)
        self.calendar = calendar
        calendarEnds = local.date(byAdding: .day, value: Self.days, to: today) ?? today
        trips = [trip].compactMap(\.self).map { trip in
            Trip(title: TripPlan.withoutDate(trip.title), first: PlanDate.text(day: trip.start, trip.calendar), last: PlanDate.text(day: trip.end, trip.calendar),
                 stops: trip.mappedStops.map { RoutePoint(name: $0.name, latitude: $0.latitude!, longitude: $0.longitude!) })
        }
        homes = places.filter { $0.fields["kind"]?.text?.lowercased() == "home" }.compactMap(\.point)
    }
}

/// A hint for an event: Go, Maybe or Not, with the reasons. The owner still decides.
///
/// Each reason has points. Free time and a short way only support a suggestion. It needs one of these: similar events that the owner judged,
/// a clash, or a limit that the owner named in the reason for a Not.
public struct EventAdvice: Equatable, Sendable {
    public struct Reason: Equatable, Sendable {
        public let text: String
        public let points: Int
        /// It says something about the event itself, or stands in its way. Free time and a short way only support a hint.
        var decides = false
    }
    /// Nil when there is too little to judge.
    public let verdict: PlanEvent.Verdict?
    public let reasons: [Reason]
    public var text: String { (reasons.map(\.text) + (verdict == nil ? ["Too little to judge"] : [])).joined(separator: " · ") }

    enum Points {
        /// The sum from which the hint is Go. It also needs a free calendar.
        static let go = 4
        /// The sum up to which the hint is Not.
        static let not = -2

        static let free = 1, onTrip = 1, travelDay = -1
        /// Another event at that time, or a trip to another place.
        static let clash = -4
        /// One similar event says little. Several say more, and an old Not counts more than a Go.
        static let liked = 3, disliked = -4, leaning = 1
        /// As far or as expensive as something that the owner called too far or too expensive.
        static let limit = -3
        /// More expensive than each Go so far.
        static let dearer = -1
        /// By the distance from home in a straight line, in kilometres.
        static func distance(_ km: Double) -> Int { km <= 20 ? 1 : km <= 80 ? 0 : km <= 200 ? -1 : -2 }
    }

    /// The hints for the events that wait for an answer. A Maybe has one only when it says something else.
    public static func open(_ events: [PlanEvent], facts: EventFacts, now: Date, calendar: Calendar = .current) -> [String: EventAdvice] {
        let judge = EventJudge(events, facts: facts, now: now, calendar: calendar)
        return events.filter { [nil, .maybe].contains($0.verdict) && !$0.isOver(now, calendar) }.reduce(into: [:]) { found, event in
            let advice = judge.advice(event)
            if event.verdict == nil || (advice.verdict != nil && advice.verdict != .maybe) { found[event.id] = advice }
        }
    }
}

/// Compares an event with the calendar, the trip, home and the events that the owner judged. It reads nothing and changes nothing.
struct EventJudge {
    private typealias Reason = EventAdvice.Reason
    private typealias Points = EventAdvice.Points

    /// Why a Not says nothing about the taste.
    enum Obstacle: CaseIterable {
        case far, dear, time
        var words: Set<String> {
            switch self {
            case .far: ["far", "distance", "weit", "entfernt", "anreise"]
            case .dear: ["expensive", "price", "pricey", "cost", "costs", "teuer", "preis"]
            case .time: ["busy", "time", "late", "clash", "away", "zeit", "spat", "termin", "unterwegs"]
            }
        }
        init?(_ reason: String) {
            let said = Set(EventJudge.split(reason))
            guard let found = Self.allCases.first(where: { !$0.words.isDisjoint(with: said) }) else { return nil }
            self = found
        }
    }
    private struct Judged {
        let event: PlanEvent
        let verdict: PlanEvent.Verdict
        let words: Set<String>
        let obstacle: Obstacle?
        let km: Double?
        let price: Price?
    }
    private let judged: [Judged]
    private let facts: EventFacts
    private let today: Date
    private let calendar: Calendar

    init(_ events: [PlanEvent], facts: EventFacts, now: Date, calendar: Calendar) {
        (self.facts, self.calendar, today) = (facts, calendar, calendar.startOfDay(for: now))
        judged = events.compactMap { event in
            event.verdict.map { Judged(event: event, verdict: $0, words: Self.words(event), obstacle: $0 == .not ? Obstacle(event.reason) : nil, km: Self.km(event, facts.homes), price: Price(event.price)) }
        }
    }

    func advice(_ event: PlanEvent) -> EventAdvice {
        let others = judged.filter { $0.event.id != event.id }
        let trip = trip(event), taste = taste(event, others), price = price(event, others)
        let away = trip.map { $0.points == Points.clash } ?? false, onTrip = trip?.points == Points.onTrip
        let time = away ? nil : time(event, others), way = away || onTrip ? nil : way(event, others)
        var reasons = [trip, time, way, price, taste].compactMap(\.self)
        let score = reasons.reduce(0) { $0 + $1.points }
        guard reasons.contains(where: \.decides) else { return EventAdvice(verdict: nil, reasons: reasons) }
        if score <= Points.not { return EventAdvice(verdict: .not, reasons: reasons) }
        guard score >= Points.go else { return EventAdvice(verdict: .maybe, reasons: reasons) }
        if time?.points == Points.free { return EventAdvice(verdict: .go, reasons: reasons) }
        if time == nil { reasons.append(Reason(text: event.day == nil ? "No day yet" : "Calendar not checked", points: 0)) }
        return EventAdvice(verdict: .maybe, reasons: reasons)
    }

    // MARK: - The day

    private func trip(_ event: PlanEvent) -> Reason? {
        guard let start = event.day, let end = event.lastDay else { return nil }
        let first = PlanDate.text(day: start, calendar), last = PlanDate.text(day: end, calendar)
        guard let trip = facts.trips.first(where: { $0.first <= last && first <= $0.last }) else { return nil }
        let city = Self.fold(event.city), point = event.record.point
        let isNear = point.map { point in trip.stops.contains { $0.distance(to: point) <= 50_000 } } ?? false
            || !city.isEmpty && ([trip.title] + trip.stops.map(\.name)).contains { Self.fold($0).contains(city) }
        if isNear { return Reason(text: "On your trip: \(trip.title)", points: Points.onTrip) }
        if city.isEmpty, point == nil || trip.stops.isEmpty { return Reason(text: "During your trip: \(trip.title)", points: 0) }
        if first < trip.first || last > trip.last { return Reason(text: "Your trip covers a part of it: \(trip.title)", points: 0) }
        if first == last, [trip.first, trip.last].contains(first) { return Reason(text: "Travel day: \(trip.title)", points: Points.travelDay) }
        return Reason(text: "You are away then: \(trip.title)", points: Points.clash, decides: true)
    }

    private func time(_ event: PlanEvent, _ others: [Judged]) -> Reason? {
        guard let day = event.day, event.lastDay == day, let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
        let name = Self.words(event)
        // The event can be in the calendar already.
        let known = facts.calendar.map { events in events.filter { !$0.allDay && $0.end > $0.start && !(Self.fold($0.title) == Self.fold(event.title) || !name.isEmpty && name.isSubset(of: Self.words($0.title))) } }
        let going = others.filter { $0.verdict == .go }.compactMap { other in other.event.slot.map { TodayFeed.Event(title: other.event.title, start: $0.start, end: $0.end) } }
        let busy = (known ?? []) + going
        if let slot = event.slot, let clash = FreeTime.conflict(slot, in: busy) { return Reason(text: "“\(clash.title)” is at that time", points: Points.clash, decides: true) }
        guard known != nil, day >= today, next <= facts.calendarEnds else { return nil }
        if let start = event.start {
            let hour = calendar.component(.hour, from: start)
            return Reason(text: "Free that \(hour < 12 ? "morning" : hour < 17 ? "afternoon" : "evening")", points: Points.free)
        }
        let count = Set(busy.filter { $0.start < next && $0.end > day }.map(\.title)).count
        return count == 0 ? Reason(text: "Nothing else that day", points: Points.free) : Reason(text: "\(sjelCount(count, "other event")) that day", points: 0)
    }

    // MARK: - The way and the price

    private func way(_ event: PlanEvent, _ others: [Judged]) -> Reason? {
        guard let km = Self.km(event, facts.homes) else { return nil }
        let text = km < 1 ? "Near home" : "About \(Self.rounded(km)) km from home"
        let tooFar = others.filter { $0.obstacle == .far }.compactMap(\.km).min()
        if let tooFar, km >= tooFar, !others.contains(where: { $0.verdict == .go && $0.km ?? 0 >= km }) {
            return Reason(text: "\(text), and \(Self.rounded(tooFar)) km was too far before", points: Points.limit, decides: true)
        }
        return Reason(text: text, points: Points.distance(km))
    }

    private func price(_ event: PlanEvent, _ others: [Judged]) -> Reason? {
        guard let price = Price(event.price), price.amount > 0 else { return nil }
        let same = others.filter { $0.price?.currency == price.currency }
        let paid = same.filter { $0.verdict == .go }.compactMap(\.price?.amount)
        if let limit = same.filter({ $0.obstacle == .dear }).min(by: { $0.price!.amount < $1.price!.amount }), price.amount >= limit.price!.amount, !paid.contains(where: { $0 >= price.amount }) {
            return Reason(text: "\(limit.event.price) was too much before", points: Points.limit, decides: true)
        }
        guard paid.count > 1, let most = paid.max(), most > 0, price.amount > 1.5 * most else { return nil }
        return Reason(text: "More expensive than each Go so far", points: Points.dearer)
    }

    struct Price: Equatable {
        let amount: Double
        let currency: String

        /// `€24.50`, `ab 18 €` or `Free`. Nil when the currency is not clear.
        init?(_ text: String) {
            if !Set(EventJudge.split(text)).isDisjoint(with: ["free", "gratis", "kostenlos"]) { (amount, currency) = (0, "EUR"); return }
            guard let match = text.firstMatch(of: /\d+(?:[.,]\d+)*/) else { return nil }
            var parts = match.0.split { ".,".contains($0) }.map(String.init)
            // `1.200` is a thousand, `12.50` is not.
            let cents = parts.count > 1 && parts.last!.count < 3 ? parts.removeLast() : "0"
            guard let number = Double(parts.joined() + "." + cents) else { return nil }
            let known = [("€", "EUR"), ("eur", "EUR"), ("£", "GBP"), ("gbp", "GBP"), ("chf", "CHF"), ("$", "USD"), ("usd", "USD")]
            guard let found = known.first(where: { text.lowercased().contains($0.0) })?.1 ?? (text.allSatisfy { $0.isNumber || $0.isWhitespace || ".,-–".contains($0) } ? "EUR" : nil) else { return nil }
            (amount, currency) = (number, found)
        }
    }

    // MARK: - What the owner said before

    /// The verdicts for events with the same venue, kind or words. Nil when they say too little.
    private func taste(_ event: PlanEvent, _ others: [Judged]) -> Reason? {
        let words = Self.words(event)
        let similar = others.filter { $0.obstacle == nil }.map { (judged: $0, weight: weight(event, words, $0)) }.filter { $0.weight > 0 }.sorted { $0.weight > $1.weight }
        let total = similar.reduce(0) { $0 + $1.weight }
        guard total >= 2 else { return nil }
        let sum = similar.reduce(0) { $0 + ($1.judged.verdict == .go ? 1 : $1.judged.verdict == .not ? -1 : 0) * $1.weight }
        let share = Double(sum) / Double(total), isClear = similar.count > 1 && total >= 3 && abs(share) >= 0.5
        let points = abs(share) < 0.2 ? 0 : share > 0 ? (isClear ? Points.liked : Points.leaning) : (isClear ? Points.disliked : -Points.leaning)

        let counts = PlanEvent.Verdict.allCases.map { verdict in (verdict, similar.filter { $0.judged.verdict == verdict }.count) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        let isTied = counts.count > 1 && counts[0].1 == counts[1].1
        var text = "You said "
        if similar.count == 1 { text += "\(counts[0].0.title) to \(similar[0].judged.event.title)" }
        else if isTied { text += counts.map { "\($0.title) to \($1)" }.joined(separator: ", ") + " like it" }
        else { text += "\(counts[0].0.title) to \(counts[0].1)\(counts.count > 1 ? " of \(similar.count)" : "") like it" }
        // The owner's own words from the most similar one say more than a count.
        if !isTied, let said = similar.first(where: { $0.judged.verdict == counts[0].0 && !$0.judged.event.reason.isEmpty })?.judged.event.reason {
            text += ": “\(said.count > 60 ? said.prefix(59).trimmingCharacters(in: .whitespaces) + "…" : said)”"
        }
        return Reason(text: text, points: points, decides: true)
    }

    private func weight(_ event: PlanEvent, _ words: Set<String>, _ other: Judged) -> Int {
        let venue = Self.fold(event.venue), cities = [event.city, other.event.city].map(Self.fold)
        let sameVenue = !venue.isEmpty && venue == Self.fold(other.event.venue) && (cities[0] == cities[1] || cities.contains(""))
        let sameKind = !event.kind.isEmpty && Self.fold(event.kind) == Self.fold(other.event.kind)
        let shared = Self.fold(event.title) == Self.fold(other.event.title) ? 2 : min(2, words.intersection(other.words).count)
        return (sameVenue ? 2 : 0) + (sameKind ? 1 : 0) + shared
    }

    // MARK: - Words and distances

    /// Words that many events have, so they say nothing about this one.
    private static let common: Set<String> = [
        "after", "city", "date", "days", "event", "events", "from", "into", "live", "music", "night", "open", "over", "party", "show", "special", "that", "this", "ticket", "tickets", "tour", "week", "weekend",
        "with", "world", "your", "abend", "alle", "beim", "eine", "einen", "fest", "festival", "heute", "nacht", "oder", "stadt", "tage", "uber", "unter", "welt", "woche"
    ]

    static func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en")).trimmingCharacters(in: .whitespacesAndNewlines) }
    static func split(_ text: String) -> [String] { fold(text).split { !$0.isLetter && !$0.isNumber }.map(String.init) }
    static func words(_ text: String) -> Set<String> { Set(split(text).filter { $0.count > 3 && !$0.allSatisfy(\.isNumber) }).subtracting(common) }
    /// The words of the title without the place, which counts on its own.
    private static func words(_ event: PlanEvent) -> Set<String> { words(event.title).subtracting(split(event.venue) + split(event.city)) }

    private static func km(_ event: PlanEvent, _ homes: [RoutePoint]) -> Double? {
        event.record.point.flatMap { point in homes.map { $0.distance(to: point) / 1000 }.min() }
    }
    private static func rounded(_ km: Double) -> Int { km < 100 ? Int(km.rounded()) : Int((km / 10).rounded()) * 10 }
}
