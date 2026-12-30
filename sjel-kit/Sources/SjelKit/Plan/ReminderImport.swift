import CryptoKit
import Foundation

/// One reminder of Apple Reminders, as the app read it. The export file has the same format.
public struct ReminderItem: Codable, Sendable, Equatable, Identifiable {
    public var id, title, list: String
    public var notes: String?
    public var url: String?
    public var due: Date?
    public var hasTime = false
    public var alert: Date?
    /// 0 is none, 1 the highest and 9 the lowest, as in EventKit.
    public var priority = 0
    public var repeats = false
    public var hasPlace = false
    public var isShared = false

    public init(id: String, title: String, list: String, notes: String? = nil, url: String? = nil, due: Date? = nil, hasTime: Bool = false, alert: Date? = nil,
                priority: Int = 0, repeats: Bool = false, hasPlace: Bool = false, isShared: Bool = false) {
        (self.id, self.title, self.list, self.notes, self.url, self.due, self.hasTime, self.alert) = (id, title, list, notes, url, due, hasTime, alert)
        (self.priority, self.repeats, self.hasPlace, self.isShared) = (priority, repeats, hasPlace, isShared)
    }
}

/// Turns reminders into tasks, once. Each reminder always gives the same ID, so a second run adds nothing.
public struct ReminderImport: Sendable, Equatable {
    public struct Row: Identifiable, Sendable, Equatable {
        public let reminder: ReminderItem
        public let id: UUID
        public let name: String
        public let values: [String: RecordValue]
        /// It is in Sjel already.
        public let isKnown: Bool
        /// What a task cannot hold, such as `Repeats`.
        public let losses: [String]
    }
    public let rows: [Row]
    public var new: [Row] { rows.filter { !$0.isKnown } }

    /// - Parameter lists: the titles of the chosen lists.
    public init(_ reminders: [ReminderItem], lists: Set<String>, known: [SharedRecord], calendar: Calendar = .current) {
        let ids = Set(known.map(\.id))
        rows = reminders.filter { lists.contains($0.list) }.map { reminder in
            let id = Self.id(reminder.id), capture = PlanCapture(reminder.title, calendar: calendar, ignoring: Set(PlanCapture.Part.allCases))
            var values: [String: RecordValue] = ["project": .text(reminder.list)]
            if let due = reminder.due { values["due"] = .text(PlanDate.text(day: due, calendar)) }
            if let alert = reminder.alert ?? (reminder.hasTime ? reminder.due : nil) { values["remind_at"] = .text(PlanDate.text(moment: alert, calendar)) }
            if (1...4).contains(reminder.priority) { values["priority"] = "now" } else if reminder.priority == 5 { values["priority"] = "soon" }
            if let url = reminder.url, let parsed = URL(string: url), ["http", "https"].contains(parsed.scheme?.lowercased()) { values["url"] = .text(url) }
            let name = capture.recordName
            return Row(reminder: reminder, id: id, name: name.isEmpty ? "Untitled" : name, values: values, isKnown: ids.contains(id.uuidString.lowercased()),
                       losses: [reminder.repeats ? "Repeats" : nil, reminder.hasPlace ? "Alert at a place" : nil, reminder.isShared ? "Shared list" : nil].compactMap(\.self))
        }
        .sorted { ($0.reminder.list, $0.reminder.due ?? .distantFuture, $0.name) < ($1.reminder.list, $1.reminder.due ?? .distantFuture, $1.name) }
    }

    /// A UUID made of the ID of the reminder (version 5 format).
    public static func id(_ reminder: String) -> UUID {
        var bytes = Array(Insecure.SHA1.hash(data: Data("sjel.reminder:\(reminder)".utf8)).prefix(16))
        bytes[6] = bytes[6] & 0x0F | 0x50
        bytes[8] = bytes[8] & 0x3F | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}

extension RecordStore {
    /// Adds the new rows and returns one way back for all of them. It stops at the first failure and takes the others back.
    public func add(_ plan: ReminderImport) async throws -> RecordUndo {
        var undo: [RecordUndo] = []
        do {
            for row in plan.new { undo.append(try await create(.tasks, name: row.name, values: row.values, text: row.reminder.notes ?? "", id: row.id)) }
        } catch {
            for step in undo.reversed() { try? await step() }
            throw error
        }
        let steps = Array(undo.reversed())
        return { for step in steps { try await step() } }
    }
}
