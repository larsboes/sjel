import Foundation
import Observation

/// Takes one change back, also a change that still waited for a connection.
public typealias RecordUndo = @Sendable () async throws -> Void

extension RecordStore {
    /// Changes one record. The way back is a batch of the web app, or the old values when the change had to wait.
    public func save(_ kind: RecordKind, _ record: SharedRecord, values: [String: RecordValue] = [:], name: String? = nil, text: String? = nil) async throws -> RecordUndo {
        try await save(kind, [RecordChange(record, values: values, name: name, text: text)])
    }

    /// Changes several records together, with one way back for all of them.
    public func save(_ kind: RecordKind, _ changes: [RecordChange]) async throws -> RecordUndo {
        switch try await change(kind, changes) {
        case .saved(let batch):
            // Without a batch nothing was different.
            return { if !batch.isEmpty, try await self.undo(kind, batch: batch) > 0 { throw Failure.stale } }
        case .waiting:
            // It can be on its way by then, so the way back starts from the newest copy.
            return {
                let newest = try await self.records(kind)
                let back = try changes.map { change in
                    let old = change.record
                    guard let now = newest.first(where: { $0.id == old.id }) else { throw Failure.stale }
                    let before = change.values.reduce(into: [String: RecordValue]()) { $0[$1.key] = old.fields[$1.key]?.asSent ?? "" }
                    return RecordChange(now, values: before, name: change.name.map { _ in old.name }, text: change.text.map { _ in old.text })
                }
                _ = try await self.change(kind, back)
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
    /// What the bar at the bottom says, and the way back of that change.
    public struct Done: Equatable, Sendable, Identifiable {
        public let id = UUID()
        public let text: String
        let undo: RecordUndo?
        public var canUndo: Bool { undo != nil }
        public static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    }

    public let kind: RecordKind
    public private(set) var records: [SharedRecord] = []
    /// For a task the IDs of the ones that may be about the same thing.
    public private(set) var similar: [String: [String]] = [:]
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
            let alike = await store.similar(kind)
            if alike != similar { similar = alike }
            changed?(found)
        } catch { problem = error.localizedDescription }
        isLoaded = true
    }

    public func record(_ id: String) -> SharedRecord? { records.first { $0.id == id } }

    /// - Parameter done: what the bar says, such as `Done: Call the harbour`.
    @discardableResult
    public func save(_ record: SharedRecord, values: [String: RecordValue] = [:], name: String? = nil, text: String? = nil, done: String) async -> Bool {
        await save([RecordChange(record, values: values, name: name, text: text)], done: done) != nil
    }

    /// Changes all of these records or none. The answer takes exactly this change back with `undo`, also after later ones.
    @discardableResult
    public func save(_ changes: [RecordChange], done: String) async -> Done? {
        await run(changes.map(\.record.id), done: done) { [kind] store in try await store.save(kind, changes) }
    }

    @discardableResult
    public func add(name: String, values: [String: RecordValue] = [:], text: String = "", id: UUID = UUID(), done: String) async -> Bool {
        await run([id.uuidString.lowercased()], done: done) { [kind] store in try await store.create(kind, name: name, values: values, text: text, id: id) } != nil
    }

    @discardableResult
    public func delete(_ record: SharedRecord) async -> Bool {
        await run([record.id], done: "Deleted: \(record.name)") { [kind] store in
            guard case .saved(let batch) = try await store.delete(kind, record) else { return {} }
            return { if try await store.undo(kind, batch: batch) > 0 { throw RecordStore.Failure.stale } }
        } != nil
    }

    public func undo() async {
        if let last { await undo(last) }
    }

    /// Takes one change back. False when it could not.
    @discardableResult
    public func undo(_ done: Done) async -> Bool {
        guard let undo = done.undo else { return false }
        if last == done { last = nil }
        var worked = true
        do { try await undo() } catch { (problem, worked) = (error.localizedDescription, false) }
        await read()
        return worked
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
    private func run(_ ids: [String], done: String, _ work: @Sendable (RecordStore) async throws -> RecordUndo) async -> Done? {
        guard let store, !ids.isEmpty, saving.isDisjoint(with: ids) else { return nil }
        saving.formUnion(ids)
        defer { saving.subtract(ids) }
        do {
            let change = Done(text: done, undo: try await work(store))
            (last, problem) = (change, nil)
            await read()
            return change
        } catch {
            (last, problem) = (nil, error.localizedDescription)
            // Without the version of the other device, a second try would fail the same way.
            if case RecordStore.Failure.stale = error { try? await store.refresh(kind) }
            await read()
            return nil
        }
    }
}
