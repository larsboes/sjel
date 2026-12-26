import Foundation
import Observation

/// A date on the calendar, not a trigger at a particular instant. Travel doesn't shift it.
struct ReviewDay: Codable, Comparable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    init(_ date: Date, timeZone: TimeZone = .current) {
        let calendar = Self.calendar(in: timeZone)
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        year = parts.year!
        month = parts.month!
        day = parts.day!
    }

    func date(in timeZone: TimeZone = .current) -> Date? {
        let calendar = Self.calendar(in: timeZone)
        // Use noon to avoid daylight-saving transitions at midnight.
        guard let result = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
              Self(result, timeZone: timeZone) == self else { return nil }
        return result
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    private static func calendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}

struct ReviewLaterItem: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let kind: String
    let capturedAt: Date?
    let addedAt: Date
    var reviewOn: ReviewDay? = nil

    enum Timing: String, CaseIterable {
        case due = "Due for review"
        case unscheduled = "No date set"
        case scheduled = "Scheduled"
    }

    func timing(on today: ReviewDay) -> Timing {
        guard let reviewOn else { return .unscheduled }
        return reviewOn <= today ? .due : .scheduled
    }
}

struct ReviewLaterStore {
    enum Failure: Error { case invalidFile, changedOnDisk }

    private struct Document: Codable {
        let version: Int
        let items: [ReviewLaterItem]
    }

    let url: URL

    func load() throws -> [String: ReviewLaterItem] {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [:] }
        let document = try JSONDecoder().decode(Document.self, from: data)
        guard document.version == 1 else { throw Failure.invalidFile }
        var items: [String: ReviewLaterItem] = [:]
        let utc = TimeZone(secondsFromGMT: 0)!
        for item in document.items {
            guard !item.id.isEmpty, items[item.id] == nil,
                  item.reviewOn.map({ $0.date(in: utc) != nil }) ?? true else { throw Failure.invalidFile }
            items[item.id] = item
        }
        return items
    }

    func update(id: String, from expected: ReviewLaterItem?, to value: ReviewLaterItem?) throws -> [String: ReviewLaterItem] {
        var items = try load()
        guard items[id] == expected else { throw Failure.changedOnDisk }
        guard expected != value else { return items }
        items[id] = value
        let bytes = try JSONEncoder().encode(Document(version: 1, items: items.values.sorted { $0.id < $1.id }))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try bytes.write(to: url, options: .atomic)
        return items
    }
}

@MainActor @Observable final class ReviewLaterQueue {
    private let store: ReviewLaterStore
    @ObservationIgnored let undo = UndoManager()
    private(set) var items: [String: ReviewLaterItem] = [:]
    private(set) var isReady = false
    private(set) var message: String?

    init(url: URL) { store = ReviewLaterStore(url: url) }

    func reload() {
        do {
            let saved = try store.load()
            if !isReady || saved != items { undo.removeAllActions() }
            items = saved
            isReady = true
            message = nil
        } catch {
            isReady = false
            message = "Couldn’t read Review Later. The saved queue was not changed."
        }
    }

    func contains(_ id: String) -> Bool { items[id] != nil }

    func dueCount(on today: ReviewDay) -> Int {
        guard isReady else { return 0 }
        return items.values.count { $0.timing(on: today) == .due }
    }

    func orderedItems(for timing: ReviewLaterItem.Timing, today: ReviewDay) -> [ReviewLaterItem] {
        items.values.filter { $0.timing(on: today) == timing }.sorted { lhs, rhs in
            if let left = lhs.reviewOn, let right = rhs.reviewOn, left != right { return left < right }
            if lhs.addedAt != rhs.addedAt { return lhs.addedAt < rhs.addedAt }
            return lhs.id < rhs.id
        }
    }

    @discardableResult func enqueue(_ shot: Shot) -> Bool {
        guard !contains(shot.id) else { return false }
        return set(.init(id: shot.id, kind: shot.kind.rawValue, capturedAt: shot.date, addedAt: .now), id: shot.id)
    }

    func schedule(_ day: ReviewDay?, id: String) {
        guard var item = items[id] else { return }
        item.reviewOn = day
        set(item, id: id)
    }

    func remove(_ id: String) { set(nil, id: id) }

    @discardableResult private func set(_ value: ReviewLaterItem?, id: String) -> Bool {
        guard isReady else { return false }
        let before = items[id]
        guard before != value else { return false }
        do {
            items = try store.update(id: id, from: before, to: value)
            message = nil
            undo.registerUndo(withTarget: self) { target in
                MainActor.assumeIsolated { _ = target.set(before, id: id) }
            }
            undo.setActionName("Review Later")
            return true
        } catch {
            // Fail closed for handoff until we know which IDs are protected again.
            isReady = false
            message = "Couldn’t save Review Later. Reload the queue before trying again."
            return false
        }
    }
}
