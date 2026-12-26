import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Shared App Group JSON persistence for Sjel's overview widgets across macOS and iOS.
public enum SjelWidgetStore {
    #if os(macOS)
    public static let appGroupID = "52Q4FQ5XN8.io.github.larsboes.sjel"
    #else
    public static let appGroupID = "group.io.github.larsboes.sjel"
    #endif

    public static let todayWidgetKind = "io.github.larsboes.sjel.today.widget"
    public static let needsWidgetKind = "io.github.larsboes.sjel.needs.widget"
    public static let homelabWidgetKind = "io.github.larsboes.sjel.homelab.widget"
    /// The widgets that show `NowMoment`.
    public static let nowWidgetKinds = [todayWidgetKind, needsWidgetKind, homelabWidgetKind]
    public static let sleepWidgetKind = "io.github.larsboes.sjel.sleep.widget"
    public static let tripWidgetKind = "io.github.larsboes.sjel.trip.widget"

    /// After a new answer of the homelab, which the widgets read from the shared copy.
    public static func reloadNow() {
        #if canImport(WidgetKit)
        for kind in nowWidgetKinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
        #endif
    }

    public static func fileURL(fileName: String, customDirectory: URL? = nil) -> URL {
        if let customDirectory {
            return customDirectory.appendingPathComponent(fileName)
        }
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            return groupURL.appendingPathComponent(fileName)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base
            .appendingPathComponent("Sjel", isDirectory: true)
            .appendingPathComponent("Widgets", isDirectory: true)
            .appendingPathComponent(fileName)
    }

    public static func load<T: Decodable>(_ type: T.Type, fileName: String, fallback: T, customDirectory: URL? = nil) -> T {
        let url = fileURL(fileName: fileName, customDirectory: customDirectory)
        guard let data = try? Data(contentsOf: url) else { return fallback }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(T.self, from: data)) ?? fallback
    }

    public static func save<T: Encodable & Equatable>(
        _ value: T,
        fileName: String,
        widgetKind: String? = nil,
        widgetKinds: [String] = [],
        customDirectory: URL? = nil
    ) {
        let url = fileURL(fileName: fileName, customDirectory: customDirectory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return }
        if let existing = try? Data(contentsOf: url), existing == data {
            return
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            #if canImport(WidgetKit)
            if customDirectory == nil {
                for kind in widgetKinds + [widgetKind].compactMap(\.self) { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
            }
            #endif
        } catch {
            // Widget snapshot persistence is best-effort.
        }
    }
}

/// Snapshot for the Today / Now Overview widget on Mac and iPhone.
public struct SjelTodaySnapshot: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var detail: String?
        public var symbol: String
        public var routeURL: String?
        public var isLead: Bool

        public init(
            id: String,
            title: String,
            detail: String? = nil,
            symbol: String,
            routeURL: String? = nil,
            isLead: Bool = false
        ) {
            self.id = id
            self.title = title
            self.detail = detail
            self.symbol = symbol
            self.routeURL = routeURL
            self.isLead = isLead
        }
    }

    public static let fileName = "widget-today.json"

    public var updatedAt: Date
    public var items: [Item]
    public var openTasksCount: Int
    public var overdueTasksCount: Int
    public var decisionsCount: Int
    public var decisionsUrgent: Bool
    public var nextEventTitle: String?
    public var nextEventTime: Date?

    public init(
        updatedAt: Date = Date(),
        items: [Item] = [],
        openTasksCount: Int = 0,
        overdueTasksCount: Int = 0,
        decisionsCount: Int = 0,
        decisionsUrgent: Bool = false,
        nextEventTitle: String? = nil,
        nextEventTime: Date? = nil
    ) {
        self.updatedAt = updatedAt
        self.items = items
        self.openTasksCount = openTasksCount
        self.overdueTasksCount = overdueTasksCount
        self.decisionsCount = decisionsCount
        self.decisionsUrgent = decisionsUrgent
        self.nextEventTitle = nextEventTitle
        self.nextEventTime = nextEventTime
    }

    public static func load(customDirectory: URL? = nil) -> SjelTodaySnapshot {
        SjelWidgetStore.load(Self.self, fileName: fileName, fallback: SjelTodaySnapshot(), customDirectory: customDirectory)
    }

    public func save(customDirectory: URL? = nil) {
        SjelWidgetStore.save(self, fileName: Self.fileName, widgetKind: SjelWidgetStore.todayWidgetKind, customDirectory: customDirectory)
    }
}

/// Snapshot for the Sleep & Recovery widget on Mac and iPhone.
public struct SjelSleepSnapshot: Codable, Equatable, Sendable {
    public static let fileName = "widget-sleep.json"

    public var updatedAt: Date
    public var lastNightHours: Double?
    public var weekAverageHours: Double?
    public var recoveryScore: Int?
    public var recoveryState: String?
    public var circadianPhase: String
    public var isNightActive: Bool
    public var wakeTarget: Date?
    public var recentNightHours: [Double]
    public var insight: String?

    public init(
        updatedAt: Date = Date(),
        lastNightHours: Double? = nil,
        weekAverageHours: Double? = nil,
        recoveryScore: Int? = nil,
        recoveryState: String? = nil,
        circadianPhase: String = "Daylight",
        isNightActive: Bool = false,
        wakeTarget: Date? = nil,
        recentNightHours: [Double] = [],
        insight: String? = nil
    ) {
        self.updatedAt = updatedAt
        self.lastNightHours = lastNightHours
        self.weekAverageHours = weekAverageHours
        self.recoveryScore = recoveryScore
        self.recoveryState = recoveryState
        self.circadianPhase = circadianPhase
        self.isNightActive = isNightActive
        self.wakeTarget = wakeTarget
        self.recentNightHours = recentNightHours
        self.insight = insight
    }

    public static func load(customDirectory: URL? = nil) -> SjelSleepSnapshot {
        SjelWidgetStore.load(Self.self, fileName: fileName, fallback: SjelSleepSnapshot(), customDirectory: customDirectory)
    }

    public func save(customDirectory: URL? = nil) {
        SjelWidgetStore.save(self, fileName: Self.fileName, widgetKind: SjelWidgetStore.sleepWidgetKind, customDirectory: customDirectory)
    }
}

/// Snapshot for the Next Trip / Commute widget on the Mac. The iPhone uses `NextLegSnapshot`.
public struct SjelTripSnapshot: Codable, Equatable, Sendable {
    public static let fileName = "widget-trip.json"

    public var updatedAt: Date
    public var code: String?
    public var origin: String?
    public var destination: String?
    public var departs: Date?
    public var arrives: Date?
    public var platform: String?
    public var platformChanged: Bool
    public var delayMin: Int
    public var isFlight: Bool
    public var commuteSummary: String?
    public var commuteDurationMin: Int?
    public var note: String?

    public init(
        updatedAt: Date = Date(),
        code: String? = nil,
        origin: String? = nil,
        destination: String? = nil,
        departs: Date? = nil,
        arrives: Date? = nil,
        platform: String? = nil,
        platformChanged: Bool = false,
        delayMin: Int = 0,
        isFlight: Bool = false,
        commuteSummary: String? = nil,
        commuteDurationMin: Int? = nil,
        note: String? = nil
    ) {
        self.updatedAt = updatedAt
        self.code = code
        self.origin = origin
        self.destination = destination
        self.departs = departs
        self.arrives = arrives
        self.platform = platform
        self.platformChanged = platformChanged
        self.delayMin = delayMin
        self.isFlight = isFlight
        self.commuteSummary = commuteSummary
        self.commuteDurationMin = commuteDurationMin
        self.note = note
    }

    public var hasBookedLeg: Bool {
        origin != nil && destination != nil && departs != nil
    }

    public static func load(customDirectory: URL? = nil) -> SjelTripSnapshot {
        SjelWidgetStore.load(Self.self, fileName: fileName, fallback: SjelTripSnapshot(), customDirectory: customDirectory)
    }

    public func save(customDirectory: URL? = nil) {
        SjelWidgetStore.save(self, fileName: Self.fileName, widgetKind: SjelWidgetStore.tripWidgetKind, customDirectory: customDirectory)
    }
}

/// The next legs for the trip widget on the iPhone. It holds all of them, so the widget goes on to the next leg without the app.
public struct NextLegSnapshot: Codable, Equatable, Sendable {
    /// Live data, with the time until the widget may show it.
    public struct Live: Codable, Equatable, Sendable {
        /// A platform from longer ago can be wrong.
        static let lifetime: TimeInterval = 30 * 60
        public let platform: String?
        public let platformChanged: Bool
        public let delayMin: Int
        public let cancelled: Bool
        let until: Date
    }

    public struct Leg: Codable, Equatable, Sendable {
        public let title: String
        public let tripTitle: String
        public let systemImage: String
        public let platformLabel: String
        public let from: String?
        public let to: String?
        public let time: TripTime
        public let day: Date
        public let dayZone: TimeZone
        public let seat: String?
        public let stay: String?
        let until: Date
        public internal(set) var live: Live?
        /// When the homelab sent it. Nil for a ticket from the vault, which does not age.
        public let savedAt: Date?

        public var route: String { [from, to].compactMap { $0 }.joined(separator: " → ") }
        public var dayText: String { TripTime.style(.dateTime.weekday(.abbreviated).day().month(.abbreviated), dayZone).format(day) }
        public func isOld(at date: Date) -> Bool { savedAt.map { date.timeIntervalSince($0) > TripCopy.oldAfter } ?? false }
    }

    /// What the widget shows from one moment on.
    public struct Moment: Equatable, Sendable {
        public let date: Date
        /// Nil when no leg is left.
        public let leg: Leg?

        /// An invented leg for the widget gallery.
        public static var sample: Moment {
            let departs = Date.now.addingTimeInterval(40 * 60)
            return NextLegSnapshot([TripLeg(BookedLeg(id: "sample", mode: .train, tripName: "Weekend in Berlin", noteRelativePath: nil, code: "ICE 542",
                                                      origin: "Hamburg Hbf", destination: "Berlin Hbf", departs: departs,
                                                      arrives: departs.addingTimeInterval(110 * 60)))]).timeline()[0]
        }
    }

    /// The Mac app writes `SjelTripSnapshot` under the same name, in its own folder.
    public static let fileName = SjelTripSnapshot.fileName
    /// A countdown starts this long before the departure.
    public static let countdown: TimeInterval = 24 * 3600
    /// The widget needs no more before the app opens again.
    static let limit = 12

    public let legs: [Leg]

    public init(_ legs: [TripLeg] = [], savedAt: Date? = nil, live: BookedLegLiveStatus? = nil, now: Date = .now) {
        self.legs = legs.filter { $0.until(live: live) > now }.prefix(Self.limit).map { leg in
            let status = live.flatMap { $0.isLive && $0.code == leg.booked?.code ? $0 : nil }
            return Leg(title: leg.title, tripTitle: leg.tripTitle, systemImage: leg.systemImage, platformLabel: (leg.mode ?? .train).platformLabel,
                       from: leg.from, to: leg.to, time: leg.time, day: leg.day, dayZone: leg.dayZone, seat: leg.booked?.coachSeat, stay: leg.stay,
                       until: leg.until(live: live), live: status.map {
                           Live(platform: $0.platform, platformChanged: $0.platformChanged, delayMin: $0.delayMin, cancelled: $0.cancelled,
                                until: now.addingTimeInterval(Live.lifetime))
                       }, savedAt: leg.isFromHomelab ? savedAt : nil)
        }
    }

    /// The leg at a time, without live data that is too old.
    func leg(at date: Date) -> Leg? {
        guard var leg = legs.first(where: { $0.until > date }) else { return nil }
        if let live = leg.live, live.until <= date { leg.live = nil }
        return leg
    }

    /// Every moment at which the widget changes, from `now` on.
    public func timeline(now: Date = .now) -> [Moment] {
        let changes = legs.flatMap { leg in
            [leg.until, leg.live?.until, leg.time.starts, leg.time.starts?.addingTimeInterval(-Self.countdown),
             leg.savedAt?.addingTimeInterval(TripCopy.oldAfter + 1)].compactMap { $0 }
        }
        return ([now] + Set(changes).filter { $0 > now }.sorted()).map { Moment(date: $0, leg: leg(at: $0)) }
    }

    public static func load(customDirectory: URL? = nil) -> NextLegSnapshot {
        SjelWidgetStore.load(Self.self, fileName: fileName, fallback: NextLegSnapshot(), customDirectory: customDirectory)
    }

    public func save(customDirectory: URL? = nil) {
        SjelWidgetStore.save(self, fileName: Self.fileName, widgetKind: SjelWidgetStore.tripWidgetKind, customDirectory: customDirectory)
    }
}
