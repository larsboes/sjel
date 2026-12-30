import Foundation
import Observation

/// Takes one change back, also a change that still waited for a connection.
public typealias RecordUndo = @Sendable () async throws -> Void

extension RecordStore {
    /// Changes one record. The way back is a batch of the web app, or the old values when the change had to wait.
    public func save(_ kind: RecordKind, _ record: SharedRecord, values: [String: RecordValue] = [:], name: String? = nil, text: String? = nil) async throws -> RecordUndo {
        switch try await change(kind, [RecordChange(record, values: values, name: name, text: text)]) {
        case .saved(let batch):
            // Without a batch nothing was different.
            return { if !batch.isEmpty, try await self.undo(kind, batch: batch) > 0 { throw Failure.stale } }
        case .waiting:
            // It can be on its way by then, so the way back starts from the newest copy.
            let before = values.reduce(into: [String: RecordValue]()) { $0[$1.key] = record.fields[$1.key]?.asSent ?? "" }
            return {
                guard let now = try await self.records(kind).first(where: { $0.id == record.id }) else { throw Failure.stale }
                _ = try await self.change(kind, [RecordChange(now, values: before, name: name.map { _ in record.name }, text: text.map { _ in record.text })])
            }
        }
    }

    public func create(_ kind: RecordKind, name: String, values: [String: RecordValue] = [:], text: String = "", id: UUID = UUID()) async throws -> RecordUndo {
        let key = id.uuidString.lowercased()
        switch try await add(kind, name: name, values: values, text: text, id: id) {
        case .saved(let batch): return { if !batch.isEmpty, try await self.undo(kind, batch: batch) > 0 { throw Failure.stale } }
        case .waiting:
            return {
                if try await self.withdraw(kind, id: key) { return }
                guard let now = try await self.records(kind).first(where: { $0.id == key }) else { return }
                _ = try await self.delete(kind, now)
            }
        }
    }
}

extension RecordValue {
    /// The web app takes a single value as a text, also a number.
    var asSent: RecordValue {
        switch self {
        case .list, .group: self
        default: .text(text ?? "")
        }
    }
}

/// The records of one kind for the screens: the copy at once, then the newest ones, with one way to change them and to take the last change back.
@MainActor @Observable
public final class RecordBook {
    /// What the bar at the bottom says.
    public struct Done: Equatable, Sendable, Identifiable {
        public let id = UUID()
        public let text: String
        let undo: RecordUndo?
        public var canUndo: Bool { undo != nil }
        public static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    }

    public let kind: RecordKind
    public private(set) var records: [SharedRecord] = []
    /// False until the copy was read once.
    public private(set) var isLoaded = false
    public private(set) var isEditable = false
    /// The last request got no answer, so the records can be old.
    public private(set) var isOffline = false
    /// Changes of any kind on this device that wait for a connection.
    public private(set) var waiting = 0
    public private(set) var refused: [RecordStore.Problem] = []
    public private(set) var last: Done?
    public private(set) var problem: String?
    /// The records that are being saved.
    public private(set) var saving: Set<String> = []
    /// Runs after each change of the list, for example to plan the alerts again.
    @ObservationIgnored public var changed: (@MainActor ([SharedRecord]) -> Void)?
    @ObservationIgnored private let store: RecordStore?

    public init(_ kind: RecordKind, store: RecordStore?) { (self.kind, self.store) = (kind, store) }

    /// The copy first, so the screen never waits for the network.
    public func open() async {
        await read()
        await refresh()
    }

    public func refresh() async {
        guard let store else { return }
        do {
            try await store.refresh(kind)
            isOffline = false
        } catch RecordStore.Failure.unreachable { isOffline = true } catch { problem = error.localizedDescription }
        await read()
    }

    private func read() async {
        guard let store else { isLoaded = true; return }
        do {
            let found = try await store.records(kind)
            (isEditable, waiting) = (await store.canEdit(kind), try await store.waitingCount())
            refused = try await store.problems().filter { $0.kind == kind }
            if found != records { records = found }
            changed?(found)
        } catch { problem = error.localizedDescription }
        isLoaded = true
    }

    public func record(_ id: String) -> SharedRecord? { records.first { $0.id == id } }

    /// - Parameter done: what the bar says, such as `Done: Call the harbour`.
    @discardableResult
    public func save(_ record: SharedRecord, values: [String: RecordValue] = [:], name: String? = nil, text: String? = nil, done: String) async -> Bool {
        await run(record.id, done: done) { [kind] store in try await store.save(kind, record, values: values, name: name, text: text) }
    }

    @discardableResult
    public func add(name: String, values: [String: RecordValue] = [:], text: String = "", id: UUID = UUID(), done: String) async -> Bool {
        await run(id.uuidString.lowercased(), done: done) { [kind] store in try await store.create(kind, name: name, values: values, text: text, id: id) }
    }

    @discardableResult
    public func delete(_ record: SharedRecord) async -> Bool {
        await run(record.id, done: "Deleted: \(record.name)") { [kind] store in
            guard case .saved(let batch) = try await store.delete(kind, record) else { return {} }
            return { if try await store.undo(kind, batch: batch) > 0 { throw RecordStore.Failure.stale } }
        }
    }

    public func undo() async {
        guard let undo = last?.undo else { return }
        last = nil
        do { try await undo() } catch { problem = error.localizedDescription }
        await read()
    }

    public func dismiss() { (last, problem) = (nil, nil) }
    /// Says in the same bar what a screen did beside the records, such as a new event in a calendar.
    public func report(_ text: String, undo: RecordUndo? = nil) { (last, problem) = (Done(text: text, undo: undo), nil) }
    public func fail(_ text: String) { (last, problem) = (nil, text) }
    public func dismissRefused(_ id: UUID) async {
        try? await store?.dismissProblem(id)
        await read()
    }

    /// One change of a record at a time, because each one starts from the revision that the one before made.
    private func run(_ id: String, done: String, _ work: @Sendable (RecordStore) async throws -> RecordUndo) async -> Bool {
        guard let store, saving.insert(id).inserted else { return false }
        defer { saving.remove(id) }
        do {
            let undo = try await work(store)
            (last, problem) = (Done(text: done, undo: undo), nil)
            await read()
            return true
        } catch {
            (last, problem) = (nil, error.localizedDescription)
            await read()
            return false
        }
    }
}
