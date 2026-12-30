import Foundation

/// Reads what a web page says about an event, on this device: the data for search engines (schema.org JSON-LD), else its title.
/// It runs no scripts and sends no cookies. The owner sees and corrects the result before anything is saved.
public struct EventPageReader: Sendable {
    public struct Found: Equatable, Sendable {
        public var name = ""
        public var values: [String: RecordValue] = [:]
        /// The page had no data about an event, so only its title is known.
        public var isGuess = true
    }
    public enum Failure: LocalizedError, Equatable {
        case noLink, unreachable, notAPage
        public var errorDescription: String? {
            switch self {
            case .noLink: "This is no web link."
            case .unreachable: "The page does not answer. You can type the event yourself."
            case .notAPage: "This link opens no web page. You can type the event yourself."
            }
        }
    }
    public typealias Load = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    static let limit = 6_000_000
    let load: Load

    public init(load: Load? = nil) {
        self.load = load ?? { request in
            let settings = URLSessionConfiguration.ephemeral
            (settings.timeoutIntervalForRequest, settings.timeoutIntervalForResource, settings.httpShouldSetCookies) = (15, 30, false)
            let session = URLSession(configuration: settings)
            defer { session.finishTasksAndInvalidate() }
            return try await session.data(for: request)
        }
    }

    public func read(_ url: URL) async throws -> Found {
        guard ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { throw Failure.noLink }
        var request = URLRequest(url: url)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let answer = try? await load(request)
        guard let (data, response) = answer, (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 200) else { throw Failure.unreachable }
        guard data.count <= Self.limit, response.mimeType.map({ $0.contains("html") || $0.contains("xml") }) ?? true else { throw Failure.notAPage }
        return Self.parse(String(decoding: data, as: UTF8.self), url: url)
    }

    public static func parse(_ html: String, url: URL) -> Found {
        var found = Found()
        found.values["url"] = .text(url.absoluteString)
        for block in blocks(html) {
            guard let json = try? JSONSerialization.jsonObject(with: Data(block.utf8), options: .fragmentsAllowed), let event = event(in: json, depth: 0) else { continue }
            fill(&found, event)
            if !found.name.isEmpty { return found }
        }
        found.name = clean(meta("og:title", html) ?? between("<title", "</title>", html).flatMap { title in title.firstIndex(of: ">").map { String(title[title.index(after: $0)...]) } } ?? "")
        return found
    }

    private static func blocks(_ html: String) -> [String] {
        html.matches(of: /(?is)<script[^>]*application\/ld\+json[^>]*>(.*?)<\/script>/).map { String($0.1) }
    }

    /// The first event in the data, also inside a list, a `@graph` or the page that is about it.
    private static func event(in json: Any, depth: Int) -> [String: Any]? {
        guard depth < 6 else { return nil }
        if let list = json as? [Any] { return list.prefix(200).lazy.compactMap { event(in: $0, depth: depth + 1) }.first }
        guard let object = json as? [String: Any] else { return nil }
        let types = (object["@type"] as? [String]) ?? [(object["@type"] as? String) ?? ""]
        if object["startDate"] != nil, types.contains(where: { $0.hasSuffix("Event") || $0.hasSuffix("Festival") }) { return object }
        return ["@graph", "mainEntity", "about", "itemListElement", "item", "event", "events", "subEvent"].lazy.compactMap { key in object[key].flatMap { event(in: $0, depth: depth + 1) } }.first
    }

    private static func fill(_ found: inout Found, _ event: [String: Any]) {
        func set(_ field: String, _ value: String?) { if let value, !value.isEmpty { found.values[field] = .text(value) } }
        found.name = clean(event["name"] as? String ?? "")
        found.isGuess = false
        set("kind", kind(event["@type"]))
        let start = moment(event["startDate"]), end = moment(event["endDate"])
        set("day", start?.day)
        set("time", start?.time)
        // A concert that ends after midnight still belongs to its evening.
        if let end, let start, end.day != start.day, !(end.time.map { $0 < "06:00" } ?? false && start.time != nil && isNext(end.day, start.day)) { set("end_day", end.day) }
        set("end_time", end?.time)
        let location = (event["location"] as? [Any])?.compactMap { $0 as? [String: Any] }.first ?? event["location"] as? [String: Any]
        set("venue", (location?["name"] as? String ?? event["location"] as? String).map(clean))
        if let address = location?["address"] as? [String: Any] {
            set("city", (address["addressLocality"] as? String).map(clean))
            let country = (address["addressCountry"] as? [String: Any])?["name"] as? String ?? address["addressCountry"] as? String
            set("country", country.map { $0.count == 2 ? Locale(identifier: "en").localizedString(forRegionCode: $0) ?? $0 : clean($0) })
        }
        if let geo = location?["geo"] as? [String: Any], let lat = number(geo["latitude"]), let lon = number(geo["longitude"]), abs(lat) <= 90, abs(lon) <= 180, lat != 0 || lon != 0 {
            found.values["coordinates"] = .words([String(lat), String(lon)])
        }
        if let offer = (event["offers"] as? [Any])?.compactMap({ $0 as? [String: Any] }).first ?? event["offers"] as? [String: Any], let price = number(offer["lowPrice"] ?? offer["price"]) {
            let currency = offer["priceCurrency"] as? String ?? "EUR"
            set("price", price == 0 ? "Free" : price.formatted(.currency(code: currency).precision(.fractionLength(price == price.rounded() ? 0 : 2)).locale(Locale(identifier: "en"))))
        }
        set("summary", (event["description"] as? String).map { String(clean($0).prefix(300)) })
    }

    /// `music` for a `MusicEvent`, `visual arts` for a `VisualArtsEvent`. A plain `Event` has no kind.
    private static func kind(_ type: Any?) -> String? {
        ((type as? [String]) ?? [type as? String ?? ""]).lazy.map { type in
            (type.split(separator: "/").last ?? "").replacing(/Event$/, with: "").replacing(/([a-z])([A-Z])/) { "\($0.1) \($0.2)" }.lowercased()
        }.first { !$0.isEmpty }
    }

    /// The day and the clock time as the page writes them, so a concert in another time zone keeps its local time.
    private static func moment(_ value: Any?) -> (day: String, time: String?)? {
        guard let text = value as? String, let match = text.firstMatch(of: /^(\d{4}-\d{2}-\d{2})(?:[T ](\d{2}:\d{2}))?/), PlanDate.day(String(match.1)) != nil else { return nil }
        let time = match.2.map(String.init)
        // Many pages write midnight for "no time known".
        return (String(match.1), time == "00:00" ? nil : time)
    }
    private static func isNext(_ day: String, _ before: String) -> Bool {
        guard let a = PlanDate.day(before), let b = PlanDate.day(day) else { return false }
        return Calendar.current.dateComponents([.day], from: a, to: b).day == 1
    }
    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        return (value as? String).flatMap { Double($0.replacing(",", with: ".")) }
    }
    private static func meta(_ name: String, _ html: String) -> String? {
        for tag in html.matches(of: /(?i)<meta\s[^>]*>/) {
            let text = String(tag.0)
            guard text.contains("\"\(name)\"") || text.contains("'\(name)'") else { continue }
            if let content = text.firstMatch(of: /(?i)content\s*=\s*"([^"]*)"/) ?? text.firstMatch(of: /(?i)content\s*=\s*'([^']*)'/) { return String(content.1) }
        }
        return nil
    }
    private static func between(_ start: String, _ end: String, _ html: String) -> String? {
        guard let open = html.range(of: start, options: .caseInsensitive), let close = html.range(of: end, options: .caseInsensitive, range: open.upperBound..<html.endIndex) else { return nil }
        return String(html[open.upperBound..<close.lowerBound])
    }

    /// Without tags and with the usual signs of HTML as text.
    static func clean(_ text: String) -> String {
        var out = text.replacing(/<[^>]+>/, with: " ")
        for (name, sign) in [("&quot;", "\""), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&ndash;", "–"), ("&mdash;", "—"), ("&auml;", "ä"), ("&ouml;", "ö"), ("&uuml;", "ü"), ("&Auml;", "Ä"), ("&Ouml;", "Ö"), ("&Uuml;", "Ü"), ("&szlig;", "ß")] {
            out = out.replacing(name, with: sign)
        }
        out = out.replacing(/&#(x?)([0-9a-fA-F]{1,6});/) { match in
            UInt32(match.2, radix: match.1.isEmpty ? 10 : 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? ""
        }
        return out.replacing("&amp;", with: "&").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
