import Foundation
import SwiftUI

/// One typed step of a change, with the names of the web app (`Operation` in `web/src/lib/trips/model.ts`).
public enum TripOperation: Codable, Sendable, Equatable {
    /// To the end of the day.
    case moveItem(itemID: String, dayID: String)
    /// A leg or a stay from a mail, on the day with this date. The homelab adds the same booking once.
    case addBooking(date: String, item: BookedItem, source: BookingSource)

    private enum CodingKeys: String, CodingKey { case type, item = "item_id", day = "day_id", date, booking = "item", source }

    public init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        switch try box.decode(String.self, forKey: .type) {
        case "move_item":
            self = .moveItem(itemID: try box.decode(String.self, forKey: .item), dayID: try box.decode(String.self, forKey: .day))
        case "add_booking":
            self = .addBooking(date: try box.decode(String.self, forKey: .date), item: try box.decode(BookedItem.self, forKey: .booking), source: try box.decode(BookingSource.self, forKey: .source))
        default: throw DecodingError.dataCorruptedError(forKey: .type, in: box, debugDescription: "Unknown operation")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .moveItem(let item, let day):
            try box.encode("move_item", forKey: .type)
            try box.encode(item, forKey: .item)
            try box.encode(day, forKey: .day)
        case .addBooking(let date, let item, let source):
            try box.encode("add_booking", forKey: .type)
            try box.encode(date, forKey: .date)
            try box.encode(item, forKey: .booking)
            try box.encode(source, forKey: .source)
        }
    }
}

/// A change of a trip that was made on this device.
public struct TripEdit: Codable, Sendable, Equatable, Identifiable {
    public enum Work: Codable, Sendable, Equatable {
        case change([TripOperation])
        /// Brings `revision` back, which is the trip before the edit `of`.
        case undo(of: String, revision: Int)
    }
    public enum State: Codable, Sendable, Equatable {
        /// Sent, but nobody knows yet whether the homelab has it. Also the state while it is on its way.
        case unconfirmed
        /// The homelab does not have it.
        case notSaved
        /// The trip after the edit has this revision.
        case saved(revision: Int)
    }

    /// The `change_id`. The homelab stores each one once.
    public internal(set) var id: String
    public let tripID: String
    /// Names the edit for the owner, such as "Move Harbour Museum to Friday".
    public let summary: String
    /// The revision that the owner saw.
    public internal(set) var base: Int
    public let work: Work
    public internal(set) var state: State = .unconfirmed

    var revision: Int? { if case .saved(let revision) = state { revision } else { nil } }
    var isUndo: Bool { if case .undo = work { true } else { false } }
}

/// One entry of `GET /api/trips/<id>/revisions`.
public struct TripRevision: Decodable, Sendable, Equatable, Identifiable {
    public var id: Int { revision }
    public let revision: Int
    public let summary: String
    public let savedAt: Date?
    let changeID: String?

    private enum CodingKeys: String, CodingKey { case revision, summary, savedAt = "saved_at", changeID = "change_id" }

    public init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        revision = try box.decode(Int.self, forKey: .revision)
        summary = try box.decode(String.self, forKey: .summary)
        savedAt = try? Date(box.decode(String.self, forKey: .savedAt), strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        changeID = try box.decodeIfPresent(String.self, forKey: .changeID)
    }
}

/// Another device changed the trip first, so the homelab did not save the edit.
public struct TripEditConflict: Sendable, Equatable, Identifiable {
    public var id: String { edit.id }
    public let edit: TripEdit
    /// What was saved since the owner's revision, the newest first. Empty when the list did not load.
    public let since: [TripRevision]
}

public enum TripEditOutcome: Sendable, Equatable {
    /// Load the trip again to show it.
    case saved(revision: Int)
    case conflict(TripEditConflict)
    /// The homelab gives this reason. The edit is not kept.
    case refused(String)
    /// The answer got lost. `settle` finds out what happened.
    case unconfirmed
    case noAccess
}

/// Changes trips in the web app, one after the other, and remembers the edits of this device for undo.
///
/// Each edit is in the file before it goes out, so an edit whose answer got lost is not forgotten. Nothing is sent again by itself.
public actor TripEditor {
    /// Saved edits that stay for undo, for each trip.
    static let kept = 20

    private struct History: Codable {
        var format = 1
        var edits: [TripEdit] = []
    }
    private enum Reply {
        case trip, noAccess, none
        case refused(status: Int, String)
    }

    private let server: URL
    private let file: URL
    private let transport: RecordStore.Send
    private var last: Task<Void, Never>?

    /// - Parameter folder: must be private to the app, because the edits name places.
    public init(server: URL, folder: URL, send: RecordStore.Send? = nil) {
        self.server = server
        file = folder.appending(path: "trip-edits.json")
        transport = send ?? HomelabSession.send(timeout: 10)
    }

    // MARK: Read

    /// Edits that are not in the trip, or perhaps not. The owner sends them again or discards them.
    public func open(_ tripID: String) throws -> [TripEdit] {
        try history().edits.filter { $0.tripID == tripID && $0.revision == nil && !$0.isUndo }
    }

    /// The edit that `undo` takes back. Nil when another device changed the trip since.
    public func undoable(_ tripID: String, revision: Int) throws -> TripEdit? {
        try history().edits.last { $0.tripID == tripID && $0.revision == revision && !$0.isUndo }
    }

    // MARK: Change

    /// - Parameter base: the revision of the trip on the screen.
    public func change(_ tripID: String, base: Int, summary: String, _ operations: [TripOperation]) async -> TripEditOutcome {
        await inOrder { await $0.send(TripEdit(id: Self.newID(), tripID: tripID, summary: summary, base: base, work: .change(operations))) }
    }

    /// Sends an open edit again, for the revision that the owner sees now.
    public func again(_ id: String, base: Int) async -> TripEditOutcome {
        await inOrder { editor in
            guard var edit = (try? await editor.history())?.edits.first(where: { $0.id == id && $0.revision == nil }) else {
                return .refused("This change is not waiting any more.")
            }
            if edit.base != base {
                // The first try can still arrive. It then fails or makes this one fail, because each revision takes one change.
                edit.id = Self.newID()
                edit.base = base
            }
            edit.state = .unconfirmed
            return await editor.send(edit, replacing: id)
        }
    }

    /// Takes the last edit of this device back. The plan before it becomes a new revision, so nothing is deleted.
    public func undo(_ tripID: String, revision: Int) async -> TripEditOutcome {
        await inOrder { editor in
            guard let edit = try? await editor.undoable(tripID, revision: revision) else {
                return .refused("The trip changed on another device, so there is nothing to undo.")
            }
            let work = TripEdit.Work.undo(of: edit.id, revision: edit.base)
            // After a lost answer, the same undo goes out again and counts once.
            let lost = (try? await editor.history())?.edits.first { $0.tripID == tripID && $0.work == work && $0.base == revision }
            return await editor.send(lost ?? TripEdit(id: Self.newID(), tripID: tripID, summary: "Undo \(edit.summary)", base: revision, work: work))
        }
    }

    public func discard(_ id: String) async throws {
        try await inOrder { editor in try await editor.update { $0.removeAll { $0.id == id && $0.revision == nil } } }
    }

    /// Asks the homelab which open edits it has. Call it when the homelab answers again and at the start of the app.
    /// Returns false when it does not answer.
    public func settle(_ tripID: String) async throws -> Bool {
        try await inOrder { editor in
            let open = try await editor.history().edits.filter { $0.tripID == tripID && $0.revision == nil }
            guard !open.isEmpty else { return true }
            guard let revisions = await editor.revisions(tripID) else { return false }
            for edit in open {
                if let saved = revisions.first(where: { $0.changeID == edit.id }) {
                    try await editor.landed(edit, saved.revision)
                } else {
                    try await editor.missed(edit)
                }
            }
            return true
        }
    }

    // MARK: Send

    private func send(_ edit: TripEdit, replacing old: String? = nil) async -> TripEditOutcome {
        do {
            try update { edits in
                edits.removeAll { $0.id == edit.id || $0.id == old }
                edits.append(edit)
            }
        } catch { return .refused("This device could not note the change first, so it was not sent.") }

        // When a later note in the file fails, the edit stays unconfirmed there, and `settle` corrects it.
        switch await post(edit) {
        case .trip:
            // The homelab saves a change only as the revision after its base. Its answer can already be a later trip.
            try? landed(edit, edit.base + 1)
            return .saved(revision: edit.base + 1)
        case .noAccess:
            // The saved edits go, like the copy of the trip. Only this device has the open ones.
            try? update { $0.removeAll { $0.revision != nil } }
            return .noAccess
        case .refused(409, let reason):
            let revisions = await revisions(edit.tripID)
            if let saved = revisions?.first(where: { $0.changeID == edit.id }) {
                try? landed(edit, saved.revision)
                return .saved(revision: saved.revision)
            }
            // The homelab also says 409 for a trip that it keeps closed.
            let isStale = revisions.map { ($0.first?.revision ?? 0) != edit.base } ?? true
            guard isStale, !edit.isUndo else {
                try? update { $0.removeAll { $0.id == edit.id } }
                return .refused(isStale ? "The trip changed on another device, so there is nothing to undo." : reason)
            }
            try? missed(edit)
            var kept = edit
            kept.state = .notSaved
            return .conflict(TripEditConflict(edit: kept, since: (revisions ?? []).filter { $0.revision > edit.base }))
        case .refused(_, let reason):
            try? update { $0.removeAll { $0.id == edit.id } }
            return .refused(reason)
        case .none:
            return .unconfirmed
        }
    }

    private func post(_ edit: TripEdit) async -> Reply {
        struct Change: Encodable { let base_revision: Int, summary, change_id: String, operations: [TripOperation] }
        struct Restore: Encodable { let base_revision, revision: Int, change_id: String }
        struct Trip: Decodable { let revision: Int }
        struct Refusal: Decodable { let error: String }

        let path: String, body: Data?
        switch edit.work {
        case .change(let operations):
            path = "changes"
            body = try? JSONEncoder().encode(Change(base_revision: edit.base, summary: edit.summary, change_id: edit.id, operations: operations))
        case .undo(_, let revision):
            path = "restore"
            body = try? JSONEncoder().encode(Restore(base_revision: edit.base, revision: revision, change_id: edit.id))
        }
        var request = URLRequest(url: address(edit.tripID, path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Sjel")
        request.httpBody = body
        guard let (data, response) = try? await transport(request), let status = (response as? HTTPURLResponse)?.statusCode else { return .none }
        if status == 403 { return .noAccess }
        if status == 200, (try? JSONDecoder().decode(Trip.self, from: data)) != nil { return .trip }
        // Any other answer comes from something in front of the web app, or from a web app in trouble.
        guard (400..<500).contains(status), let refusal = try? JSONDecoder().decode(Refusal.self, from: data) else { return .none }
        return .refused(status: status, refusal.error)
    }

    /// The newest first. Nil when the homelab does not answer.
    private func revisions(_ tripID: String) async -> [TripRevision]? {
        guard let (data, response) = try? await transport(URLRequest(url: address(tripID, "revisions"))),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode([TripRevision].self, from: data)
    }

    private func address(_ tripID: String, _ path: String) -> URL { server.appending(path: "api/trips/\(tripID)/\(path)") }
    private static func newID() -> String { UUID().uuidString.lowercased() }

    /// One edit after the other, because each one names the revision before it.
    private func inOrder<T: Sendable, E: Error>(_ work: @escaping @Sendable (TripEditor) async throws(E) -> T) async throws(E) -> T {
        let before = last
        let task = Task { [self] () async -> Result<T, E> in
            await before?.value
            do throws(E) { return .success(try await work(self)) } catch { return .failure(error) }
        }
        last = Task { _ = await task.value }
        return try await task.value.get()
    }

    // MARK: File

    /// The homelab has the edit as `revision`.
    private func landed(_ edit: TripEdit, _ revision: Int) throws {
        try update { edits in
            if case .undo(let target, let restored) = edit.work {
                edits.removeAll { $0.id == edit.id || $0.id == target }
                // The trip is again as the edit before left it, so that one can be undone next.
                for index in edits.indices where edits[index].tripID == edit.tripID && edits[index].revision == restored {
                    edits[index].state = .saved(revision: revision)
                }
            } else if let index = edits.firstIndex(where: { $0.id == edit.id }) {
                edits[index].state = .saved(revision: revision)
            }
            let old = Set(edits.filter { $0.tripID == edit.tripID && $0.revision != nil }.dropLast(Self.kept).map(\.id))
            edits.removeAll { old.contains($0.id) }
        }
    }

    /// The homelab does not have the edit. An undo is not kept, because the owner can choose it again.
    private func missed(_ edit: TripEdit) throws {
        try update { edits in
            if edit.isUndo { edits.removeAll { $0.id == edit.id } }
            for index in edits.indices where edits[index].id == edit.id { edits[index].state = .notSaved }
        }
    }

    /// An unreadable file throws and stays as it is, because only this device has the open edits.
    private func history() throws -> History {
        guard FileManager.default.fileExists(atPath: file.path) else { return History() }
        return try JSONDecoder().decode(History.self, from: Data(contentsOf: file))
    }

    private func update(_ change: (inout [TripEdit]) -> Void) throws {
        var history = try history()
        change(&history.edits)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(history).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// Shows the owner's edit beside what another device saved. Closing it keeps the edit in `TripEditor.open`.
public struct SjelTripConflictSheet: View {
    let conflict: TripEditConflict
    let onRetry: () -> Void
    let onDiscard: () -> Void

    public init(conflict: TripEditConflict, onRetry: @escaping () -> Void, onDiscard: @escaping () -> Void) {
        (self.conflict, self.onRetry, self.onDiscard) = (conflict, onRetry, onDiscard)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.l) {
            Text("The trip changed on another device.")
                .font(.title3.weight(.semibold))
            Text("Your change is not saved.")
                .font(.subheadline)
                .foregroundStyle(SjelText.secondary)

            SjelCard {
                LabeledContent("Yours", value: conflict.edit.summary)
                ForEach(conflict.since) { revision in
                    Divider()
                    LabeledContent(revision.savedAt.map { "Since then, \($0.formatted(date: .omitted, time: .shortened))" } ?? "Since then", value: revision.summary)
                }
            }

            HStack(spacing: SjelSpacing.s) {
                Button("Discard", role: .cancel, action: onDiscard)
                    .buttonStyle(.bordered)
                Spacer()
                Button("Do It Again", action: onRetry)
                    .buttonStyle(.sjelProminent)
            }
        }
        .padding(SjelSpacing.l)
    }
}
