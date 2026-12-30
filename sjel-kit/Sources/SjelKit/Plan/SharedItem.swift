import Foundation

/// Something that another app shared, on its way to the web app.
public struct SharedItem: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable, Identifiable {
        case event, task, idea
        public var id: Self { self }
        public var title: String { rawValue.capitalized }
        public var symbol: String { self == .event ? "ticket" : self == .task ? PlanCapture.Kind.task.symbol : PlanCapture.Kind.idea.symbol }
        var records: RecordKind { self == .event ? .events : .tasks }
    }
    /// The ID of the record, so a second try adds nothing twice.
    public let id: UUID
    public let kind: Kind
    public let name: String
    public let values: [String: RecordValue]

    /// - Parameters:
    ///   - isTyped: the owner wrote the text, so a task and an idea take a day or a time from it. `Friday` in the title of a page is no date.
    ///   - values: what the page said about an event. A task and an idea keep only the link.
    public init(id: UUID = UUID(), kind: Kind, text: String, isTyped: Bool = true, link: URL?, values: [String: RecordValue] = [:], verdict: PlanEvent.Verdict? = nil, now: Date = .now, calendar: Calendar = .current) {
        (self.id, self.kind) = (id, kind)
        let reads = isTyped && kind != .event
        let capture = PlanCapture(text, now: now, calendar: calendar, ignoring: reads ? [] : Set(PlanCapture.Part.allCases))
        name = capture.recordName
        var fields: [String: RecordValue]
        if kind == .event {
            fields = values
            if let verdict { fields["verdict"] = .text(verdict.rawValue) }
        } else {
            fields = capture.values(kind == .idea ? .idea : .task, calendar: calendar)
        }
        if let link, ["http", "https"].contains(link.scheme?.lowercased()) { fields["url"] = .text(link.absoluteString) }
        self.values = fields
    }
}

/// The shared things that are not in the web app yet, one file each. The share sheet and the app both read them.
/// The share sheet saves here first, because iOS can end it at any moment.
public struct SharedItemQueue: Sendable {
    public enum Outcome: Equatable, Sendable {
        case saved, waiting
        /// The name of the record that has the same link.
        case known(String)
    }
    let folder: URL

    public init(folder: URL = SjelWidgetStore.fileURL(fileName: "Shared items")) { self.folder = folder }

    private func file(_ item: SharedItem) -> URL { folder.appending(path: "\(item.id.uuidString).json") }

    public func keep(_ item: SharedItem) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The app can also send while the iPhone is locked.
        try JSONEncoder().encode(item).write(to: file(item), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Without a file of a newer version, which stays for that version.
    public func items() -> [SharedItem] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(SharedItem.self, from: Data(contentsOf: $0)) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }

    /// Sends one item. Its file goes only when the record is safe.
    /// - Parameter keepsOutbox: the store stays after this call and sends later what waits. The store of the share sheet does not.
    @discardableResult
    public func send(_ item: SharedItem, to store: RecordStore, keepsOutbox: Bool) async throws -> Outcome {
        let kind = item.kind.records
        do { try await store.refresh(kind) } catch RecordStore.Failure.unreachable {
            guard keepsOutbox, await store.canEdit(kind) else { return .waiting }
        }
        let id = item.id.uuidString.lowercased()
        if let link = item.values["url"]?.text, let same = try await store.records(kind).first(where: { $0.id != id && $0.fields["url"]?.text == link }) {
            // Shared again to decide: the verdict goes to the event that is there.
            if let verdict = item.values["verdict"], verdict != same.fields["verdict"] {
                let outcome = try await store.change(kind, [RecordChange(same, values: ["verdict": verdict])])
                if outcome == .waiting, !keepsOutbox { return .waiting }
            }
            try? FileManager.default.removeItem(at: file(item))
            return .known(same.name)
        }
        let outcome = try await store.add(kind, name: item.name, values: item.values, id: item.id)
        if outcome == .waiting, !keepsOutbox { return .waiting }
        try? FileManager.default.removeItem(at: file(item))
        return outcome == .waiting ? .waiting : .saved
    }

    /// Sends everything that waits. An item that the web app refuses stays, and its reason comes back.
    public func sendAll(to store: RecordStore) async -> [String] {
        var problems: [String] = []
        for item in items() {
            do { try await send(item, to: store, keepsOutbox: true) } catch { problems.append("\(item.name): \(error.localizedDescription)") }
        }
        return problems
    }
}
