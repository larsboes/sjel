import Foundation

public struct MediaEventClusteringOptions: Equatable, Sendable {
    public var includeStills: Bool
    public var maxTimeGapSeconds: TimeInterval
    public var splitAcrossCalendarDays: Bool
    public var maxLocationGapMeters: Double?
    public var calendar: Calendar

    public init(
        includeStills: Bool = false,
        maxTimeGapSeconds: TimeInterval = 4 * 3600,
        splitAcrossCalendarDays: Bool = true,
        maxLocationGapMeters: Double? = 5_000,
        calendar: Calendar = .current
    ) {
        self.includeStills = includeStills
        self.maxTimeGapSeconds = max(0, maxTimeGapSeconds)
        self.splitAcrossCalendarDays = splitAcrossCalendarDays
        self.maxLocationGapMeters = maxLocationGapMeters
        self.calendar = calendar
    }
}

public struct MediaEventCluster: Identifiable, Equatable, Sendable {
    public let id: String
    public let startDate: Date
    public let endDate: Date
    public let entries: [IndexedMediaEntry]
    public let centerLocation: GeoCoordinate?
    public let totalBytes: Int64
    public let totalVideoDuration: Double

    public var videoCount: Int { entries.count { $0.kind == .video } }
    public var photoCount: Int { entries.count { $0.kind == .photo } }

    public var suggestedAlbumTitle: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let startDay = formatter.string(from: startDate)
        let endDay = formatter.string(from: endDate)
        return startDay == endDay ? "Event \(startDay)" : "Trip \(startDay) to \(endDay)"
    }
}

/// Groups loose video clips (and optionally stills) by calendar day, configurable time gap,
/// and GPS proximity into reviewable event or trip clusters (returned newest cluster first).
public func clusterMediaEvents(
    _ entries: [IndexedMediaEntry],
    options: MediaEventClusteringOptions = .init()
) -> [MediaEventCluster] {
    let eligible = entries.filter { options.includeStills || $0.kind == .video }
    guard !eligible.isEmpty else { return [] }

    let sorted = eligible.sorted { lhs, rhs in
        let lDate = lhs.effectiveDate
        let rDate = rhs.effectiveDate
        if lDate != rDate { return lDate < rDate }
        return lhs.path < rhs.path
    }

    var buckets: [[IndexedMediaEntry]] = []
    var current: [IndexedMediaEntry] = [sorted[0]]
    var lastKnownLocation: GeoCoordinate? = sorted[0].location

    for entry in sorted.dropFirst() {
        let previous = current[current.count - 1]
        let prevDate = previous.effectiveDate
        let nextDate = entry.effectiveDate

        let exceedsTimeGap = nextDate.timeIntervalSince(prevDate) > options.maxTimeGapSeconds
        let crossesDay = options.splitAcrossCalendarDays && !options.calendar.isDate(prevDate, inSameDayAs: nextDate)
        let exceedsDistance: Bool
        if let maxDistance = options.maxLocationGapMeters,
           let anchor = lastKnownLocation,
           let nextLocation = entry.location {
            exceedsDistance = anchor.distanceMeters(to: nextLocation) > maxDistance
        } else {
            exceedsDistance = false
        }

        if exceedsTimeGap || crossesDay || exceedsDistance {
            buckets.append(current)
            current = [entry]
            lastKnownLocation = entry.location
        } else {
            current.append(entry)
            if let nextLocation = entry.location {
                lastKnownLocation = nextLocation
            }
        }
    }
    buckets.append(current)

    return buckets.map { group in
        let start = group.first!.effectiveDate
        let end = group.last!.effectiveDate
        let locations = group.compactMap(\.location)
        let center: GeoCoordinate? = if locations.isEmpty {
            nil
        } else {
            GeoCoordinate(
                latitude: locations.reduce(0.0) { $0 + $1.latitude } / Double(locations.count),
                longitude: locations.reduce(0.0) { $0 + $1.longitude } / Double(locations.count)
            )
        }
        let totalBytes = group.reduce(Int64(0)) { $0 + $1.fileSize }
        let totalDuration = group.reduce(0.0) { $0 + ($1.duration ?? 0) }
        let id = FolderReview.key(group.map(\.path))
        return MediaEventCluster(
            id: id,
            startDate: start,
            endDate: end,
            entries: group,
            centerLocation: center,
            totalBytes: totalBytes,
            totalVideoDuration: totalDuration
        )
    }.sorted { lhs, rhs in
        if lhs.startDate != rhs.startDate { return lhs.startDate > rhs.startDate }
        return lhs.id < rhs.id
    }
}
