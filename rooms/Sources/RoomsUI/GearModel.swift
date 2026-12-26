import Foundation
import Observation
import RoomsKit
import SjelKit

/// The items of the web app for the Gear, Rooms and capture screens, with every change to them.
@MainActor @Observable public final class GearModel {
    public private(set) var items: [GearItem] = []
    public private(set) var places = GearPlaces([])
    public private(set) var isLoading = false
    /// The result of the last move.
    public private(set) var message: String?
    /// Why the items can be old, or what still waits. Nil when everything is up to date.
    public private(set) var state: String?
    /// Changes that waited and were then refused. They are not in the items.
    public private(set) var problems: [RecordStore.Problem] = []
    public var canUndo: Bool { batch != nil }

    @ObservationIgnored private let store: RecordStore?
    @ObservationIgnored private let read: @Sendable ([SharedRecord]) -> [GearItem]
    private var batch: String?

    /// - Parameters:
    ///   - store: nil while the app has no address of the web app.
    ///   - read: adds the files of the vault to the records. It runs away from the main thread.
    public init(_ store: RecordStore?, read: @escaping @Sendable ([SharedRecord]) -> [GearItem]) {
        self.store = store
        self.read = read
    }

    /// Shows the copy on the device at once, then loads what changed.
    public func load() async {
        guard let store else { state = "This build has no address of the web app."; return }
        isLoading = true
        defer { isLoading = false }
        await show()
        do {
            try await store.refresh(.items)
            await show()
        } catch {
            await show(failure: error)
        }
    }

    /// Shows the copy on the device, without a request.
    public func showCopy() async { await show() }

    /// The item with this name, whatever its case.
    public func item(named name: String) -> GearItem? { items.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame } }

    private func show(failure: (any Error)? = nil) async {
        guard let store else { return }
        do {
            let records = try await store.records(.items), read = read
            let found = await Task.detached(priority: .userInitiated) { read(records) }.value
            if found != items {
                items = found
                places = GearPlaces(found)
            }
            problems = try await store.problems().filter { $0.kind == .items }
            let waiting = try await store.waitingCount()
            let parts = [failure?.localizedDescription, waiting == 0 ? nil : "\(sjelCount(waiting, "change")) will be sent later."].compactMap { $0 }
            state = parts.isEmpty ? nil : parts.joined(separator: " ")
        } catch { state = error.localizedDescription }
    }

    /// Changes one item. An empty text removes a field.
    @discardableResult
    public func change(_ item: GearItem, _ values: [String: RecordValue]) async throws -> RecordStore.Outcome {
        try await change([RecordChange(item.record, values: values)])
    }

    /// Changes all items or none.
    @discardableResult
    public func change(_ changes: [RecordChange]) async throws -> RecordStore.Outcome {
        guard let store else { throw RecordStore.Failure.unreachable }
        let changes = changes.filter { !$0.values.isEmpty || $0.text != nil }
        guard !changes.isEmpty else { return .saved(batch: "") }
        do {
            let outcome = try await store.change(.items, changes)
            await show()
            return outcome
        } catch {
            // The next try starts from the newest values.
            if error as? RecordStore.Failure == .stale { await load() }
            throw error
        }
    }

    /// - Parameters:
    ///   - more: values beside those of a new item, such as its size after a scan.
    ///   - id: the same ID adds nothing twice.
    public func add(_ item: NewItem, day: String, more: [String: RecordValue] = [:], text: String = "", id: UUID = UUID()) async throws {
        guard let store else { throw RecordStore.Failure.unreachable }
        _ = try await store.add(.items, name: item.name, values: item.values(day: day).merging(more) { $1 }, text: text, id: id)
        await show()
    }

    /// Nil leaves the room or shelf, an empty text removes it. Returns false when nothing moved because of a problem.
    @discardableResult
    public func move(_ chosen: [GearItem], room: String?, shelf: String?) async -> Bool {
        batch = nil
        do {
            let changes = try chosen.map { RecordChange($0.record, values: try $0.placing(room: room, shelf: shelf)) }.filter { !$0.values.isEmpty }
            guard !changes.isEmpty else { message = "These items are already there."; return true }
            switch try await change(changes) {
            case .saved(let saved):
                batch = saved.isEmpty ? nil : saved
                message = "Moved \(sjelCount(changes.count, "item"))."
            case .waiting: message = "Moved \(sjelCount(changes.count, "item")) on this device."
            }
            return true
        } catch {
            message = "Nothing moved. \(error.localizedDescription)"
            return false
        }
    }

    public func undoMove() async {
        guard let store, let batch else { return }
        self.batch = nil
        do {
            let kept = try await store.undo(.items, batch: batch)
            message = kept == 0 ? nil : "\(sjelCount(kept, "item")) changed since the move and stayed."
        } catch { message = error.localizedDescription }
        await show()
    }

    public func dismissMessage() {
        message = nil
        batch = nil
    }

    public func dismiss(_ problem: RecordStore.Problem) async {
        do { try await store?.dismissProblem(problem.id) } catch { message = error.localizedDescription }
        await show()
    }
}
