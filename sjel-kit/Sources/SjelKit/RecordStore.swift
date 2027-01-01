import Foundation

/// Any JSON value of a record. A value that the app does not know stays as it is.
public enum RecordValue: Codable, Sendable, Equatable {
    case text(String), whole(Int), decimal(Double), flag(Bool), list([RecordValue]), group([String: RecordValue]), empty

    public init(from decoder: any Decoder) throws {
        let box = try decoder.singleValueContainer()
        self = if box.decodeNil() { .empty }
            else if let value = try? box.decode(Bool.self) { .flag(value) }
            else if let value = try? box.decode(Int.self) { .whole(value) }
            else if let value = try? box.decode(Double.self) { .decimal(value) }
            else if let value = try? box.decode(String.self) { .text(value) }
            else if let value = try? box.decode([RecordValue].self) { .list(value) }
            else { .group(try box.decode([String: RecordValue].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .text(let value): try box.encode(value)
        case .whole(let value): try box.encode(value)
        case .decimal(let value): try box.encode(value)
        case .flag(let value): try box.encode(value)
        case .list(let value): try box.encode(value)
        case .group(let value): try box.encode(value)
        case .empty: try box.encodeNil()
        }
    }

    public static func words(_ words: [String]) -> RecordValue { .list(words.map(RecordValue.text)) }

    /// A plain value as text. Nil for a list or a nested value.
    public var text: String? {
        switch self {
        case .text(let value): value
        case .whole(let value): String(value)
        case .decimal(let value): String(value)
        case .flag(let value): String(value)
        case .empty: ""
        case .list, .group: nil
        }
    }

    /// The plain values of a list.
    public var words: [String] { if case .list(let values) = self { values.compactMap(\.text) } else { [] } }

    /// `[[Folder/Hall Shelf|Shelf]]` names the record `Hall Shelf`. Plain text stays as it is.
    public static func linkTarget(_ value: String) -> String {
        guard value.hasPrefix("[["), value.hasSuffix("]]") else { return value }
        let link = value.dropFirst(2).dropLast(2).prefix { $0 != "|" && $0 != "#" }
        return link.split(separator: "/").last.map(String.init) ?? ""
    }

    /// Equal for the text that a form sent and the value that the web app made of it.
    fileprivate static func same(_ one: RecordValue?, _ other: RecordValue?) -> Bool {
        func plain(_ text: String) -> String { linkTarget(text.trimmingCharacters(in: .whitespacesAndNewlines)).lowercased() }
        func key(_ value: RecordValue?) -> RecordValue {
            switch value ?? .empty {
            case .list(let values): .words(Set(values.compactMap(\.text).map(plain)).subtracting([""]).sorted())
            case .group(let value): .group(value)
            case let value: .text(plain(value.text ?? ""))
            }
        }
        // A field that is missing and an empty list are the same for the owner.
        let (left, right) = (key(one), key(other)), blank: [RecordValue] = [.text(""), .list([])]
        return left == right || (blank.contains(left) && blank.contains(right))
    }
}

extension RecordValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral {
    public init(stringLiteral value: String) { self = .text(value) }
    public init(integerLiteral value: Int) { self = .whole(value) }
    public init(booleanLiteral value: Bool) { self = .flag(value) }
    public init(arrayLiteral elements: RecordValue...) { self = .list(elements) }
}

public struct SharedRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    /// Names the version that a change starts from.
    public let revision: String
    public var fields: [String: RecordValue]
    public var text: String

    public init(id: String, name: String, revision: String, fields: [String: RecordValue] = [:], text: String = "") {
        self.id = id
        self.name = name
        self.revision = revision
        self.fields = fields
        self.text = text
    }
}

/// New values for one record. What it does not name stays as it is. An empty text removes a field.
public struct RecordChange: Codable, Sendable, Equatable {
    /// The record as the screen showed it.
    public let record: SharedRecord
    public var values: [String: RecordValue]
    public var name: String?
    public var text: String?

    public init(_ record: SharedRecord, values: [String: RecordValue] = [:], name: String? = nil, text: String? = nil) {
        self.record = record
        self.values = values
        self.name = name
        self.text = text
    }

    fileprivate func applied(to record: SharedRecord) -> SharedRecord {
        var result = record
        for (field, value) in values { result.fields[field] = value == .text("") ? nil : value }
        result.name = name ?? record.name
        result.text = text ?? record.text
        return result
    }

    /// The way back from `current`, or nil when it no longer has the values of this change.
    fileprivate func reversed(from current: SharedRecord) -> RecordChange? {
        guard values.allSatisfy({ RecordValue.same(current.fields[$0.key], $0.value) }),
              name == nil || current.name == name, text == nil || current.text == text else { return nil }
        let before = values.reduce(into: [String: RecordValue]()) { $0[$1.key] = record.fields[$1.key]?.asSent ?? "" }
        return RecordChange(current, values: before, name: name.map { _ in record.name }, text: text.map { _ in record.text })
    }

    /// This change on top of the newest version, or nil when somebody else changed one of the same values.
    fileprivate func moved(to current: SharedRecord) -> RecordChange? {
        let fits = values.allSatisfy { field, value in
            let now = current.fields[field]
            return RecordValue.same(now, record.fields[field]) || RecordValue.same(now, value)
        }
        func free(_ now: String, _ before: String, _ next: String?) -> Bool { next == nil || now == before || now == next }
        guard fits, free(current.name, record.name, name), free(current.text, record.text, text) else { return nil }
        return RecordChange(current, values: values, name: name, text: text)
    }
}

/// The records of the web app with a copy on the device. The screens read the copy, so they also open without a connection.
///
/// A change goes to the web app at once. Without a connection it waits in `outbox.json` and shows in the copy already.
/// Nothing overwrites a value that another device changed: such a change goes to `problems`, and the owner decides.
public actor RecordStore {
    /// The highest format that this app reads.
    public static let format = 1
    public typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public enum Failure: LocalizedError, Equatable {
        case unreachable, newerFormat, readOnly, stale, refused(String)
        /// An undo that left this many records alone, because they have newer values.
        case kept(Int)
        var isKept: Bool { if case .kept = self { true } else { false } }
        public var errorDescription: String? {
            switch self {
            case .unreachable: "Sjel’s web app does not answer. Check Tailscale."
            case .newerFormat: "The records have a newer format. Update Sjel."
            case .readOnly: "These records cannot be changed here yet."
            case .stale: "This changed on another device. Nothing was saved."
            case .refused(let message): message
            case .kept(let count): "\(sjelCount(count, "record")) changed again since and kept the newer values."
            }
        }
    }

    public enum Outcome: Sendable, Equatable {
        /// The batch takes the change back with `undo`. It is empty when nothing was different.
        case saved(batch: String)
        /// The change is on this device and goes out with the next refresh.
        case waiting
    }

    /// A change that the web app refused. It is not in the records.
    public struct Problem: Codable, Sendable, Equatable, Identifiable {
        public let id: UUID
        public let kind: RecordKind
        public let change: RecordChange
        public let message: String
    }

    private struct Copy: Codable {
        var state: String?
        let schema: Int
        var cursor: Int?
        var editable: Bool
        var records: [SharedRecord]
        /// Only the tasks have it, and a web app from before 2027 does not send it.
        var similar: [String: [String]]?

        enum CodingKeys: String, CodingKey { case state, schema, cursor, editable, records, similar }

        init(from decoder: any Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            schema = try box.decode(Int.self, forKey: .schema)
            guard schema <= RecordStore.format else { throw Failure.newerFormat }
            state = try box.decodeIfPresent(String.self, forKey: .state)
            cursor = try box.decodeIfPresent(Int.self, forKey: .cursor)
            editable = try box.decode(Bool.self, forKey: .editable)
            records = try box.decode([SharedRecord].self, forKey: .records)
            similar = try box.decodeIfPresent([String: [String]].self, forKey: .similar)
        }
    }

    private struct DeltaCopy: Decodable {
        let schema: Int
        let delta: Bool?
        let cursor: Int?
        let editable: Bool
        let changed: [SharedRecord]?
        let deleted: [String]?
        let similar: [String: [String]]?

        enum CodingKeys: String, CodingKey { case schema, delta, cursor, editable, changed, deleted, similar }

        init(from decoder: any Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            schema = try box.decode(Int.self, forKey: .schema)
            guard schema <= RecordStore.format else { throw Failure.newerFormat }
            delta = try box.decodeIfPresent(Bool.self, forKey: .delta)
            cursor = try box.decodeIfPresent(Int.self, forKey: .cursor)
            editable = try box.decode(Bool.self, forKey: .editable)
            changed = try box.decodeIfPresent([SharedRecord].self, forKey: .changed)
            deleted = try box.decodeIfPresent([String].self, forKey: .deleted)
            similar = try box.decodeIfPresent([String: [String]].self, forKey: .similar)
        }
    }
    /// A new record, or the change of one record. The web app can have a new record already when its answer was lost.
    /// So a later change waits beside it and not in it.
    private struct Waiting: Codable, Equatable {
        let kind: RecordKind
        let isNew: Bool
        var change: RecordChange
    }
    private struct Outbox: Codable {
        var waiting: [Waiting] = []
        var problems: [Problem] = []
    }

    private let server: URL
    private let folder: URL
    private let transport: Send
    private struct OutboxStamp: Equatable {
        let inode: UInt64, size: off_t, sec: Int, nsec: Int
        static func of(_ url: URL) -> OutboxStamp? {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            return OutboxStamp(inode: info.st_ino, size: info.st_size, sec: info.st_mtimespec.tv_sec, nsec: info.st_mtimespec.tv_nsec)
        }
    }
    private var copies: [RecordKind: Copy] = [:]
    private var cachedOutbox: (stamp: OutboxStamp, value: Outbox)?
    private var last: Task<Void, Never>?

    /// - Parameters:
    ///   - folder: holds the copies. It must be private to the app, because people are in it.
    public init(server: URL, folder: URL, send: Send? = nil) {
        self.server = server
        self.folder = folder
        transport = send ?? Self.transport()
    }

    /// How the clients of the web app ask it.
    static func transport() -> Send {
        // The store keeps its own copy, and a cache would hide the answer 304.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: configuration)
        return { try await session.data(for: $0) }
    }

    // MARK: Read

    /// The copy on the device, with the changes that still wait.
    public func records(_ kind: RecordKind) throws -> [SharedRecord] {
        let waiting = try outbox().waiting.filter { $0.kind == kind }
        let changes = Dictionary(waiting.filter { !$0.isNew }.map { ($0.change.record.id, $0.change) }) { $1 }
        let saved = copy(kind)?.records ?? [], known = Set(saved.map(\.id))
        let new = waiting.filter { $0.isNew && !known.contains($0.change.record.id) }.map { $0.change.applied(to: $0.change.record) }
        return (saved + new).map { changes[$0.id]?.applied(to: $0) ?? $0 }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// For a task the IDs of the open ones that may be about the same thing, from the web app.
    public func similar(_ kind: RecordKind) -> [String: [String]] { copy(kind)?.similar ?? [:] }
    /// False until the first refresh, and while the vault still owns the kind.
    public func canEdit(_ kind: RecordKind) -> Bool { copy(kind)?.editable == true }
    public func waitingCount() throws -> Int { try outbox().waiting.count }
    public func problems() throws -> [Problem] { try outbox().problems }
    public func dismissProblem(_ id: UUID) async throws {
        try await inOrder { store in try await store.updateOutbox { $0.problems.removeAll { $0.id == id } } }
    }

    /// Sends what waits, then loads the kind when it changed.
    public func refresh(_ kind: RecordKind) async throws {
        try await inOrder { store in
            try await store.sendWaiting()
            try await store.load(kind)
        }
    }

    // MARK: Change

    /// Changes all records or none. Without a connection, each change waits by itself.
    public func change(_ kind: RecordKind, _ changes: [RecordChange]) async throws -> Outcome {
        try await inOrder { store in try await store.save(kind, changes) }
    }

    /// Adds a record. The ID comes from this device, so a second try after a lost answer adds nothing twice.
    public func add(_ kind: RecordKind, name: String, values: [String: RecordValue], text: String = "",
                    id: UUID = UUID()) async throws -> Outcome {
        let blank = SharedRecord(id: id.uuidString.lowercased(), name: name, revision: "new")
        return try await inOrder { store in
            try await store.add(Waiting(kind: kind, isNew: true, change: RecordChange(blank, values: values, name: name, text: text)))
        }
    }

    /// Deletes a record. It needs the web app, which keeps the record for `undo`.
    public func delete(_ kind: RecordKind, _ record: SharedRecord) async throws -> Outcome {
        try await inOrder { store in
            guard await store.canEdit(kind) else { throw Failure.readOnly }
            do {
                let saved: Saved = try await store.request("DELETE", "\(kind.rawValue)/\(record.id)", body: ["revision": record.revision])
                try? await store.load(kind)
                return .saved(batch: saved.batch)
            } catch is Conflict { throw Failure.stale }
        }
    }

    /// Takes a new record back that still waits on this device. False when it went out already.
    public func withdraw(_ kind: RecordKind, id: String) async throws -> Bool {
        try await inOrder { store in
            let count = try await store.waitingCount()
            try await store.updateOutbox { $0.waiting.removeAll { $0.isNew && $0.kind == kind && $0.change.record.id == id } }
            return try await store.waitingCount() < count
        }
    }

    /// Takes a saved change back. Returns how many records changed again since and stay.
    public func undo(_ kind: RecordKind, batch: String) async throws -> Int {
        struct Answer: Decodable { let kept: Int }
        return try await inOrder { store in
            do {
                let answer: Answer = try await store.request("POST", "undo", body: ["batch": batch])
                try? await store.load(kind)
                return answer.kept
            } catch let conflict as Conflict { throw Failure.refused(conflict.message) }
        }
    }

    /// Takes changes back that had to wait for a connection. They can be on their way by now, or refused.
    /// So only a record that still has the values of its change goes back. Returns how many records stay.
    public func takeBack(_ kind: RecordKind, _ changes: [RecordChange]) async throws -> Int {
        try await inOrder { store in
            var isDown = false
            do {
                try await store.sendWaiting()
                try await store.load(kind)
            } catch Failure.unreachable { isDown = true }
            let newest = try await store.records(kind)
            let back = changes.compactMap { change in newest.first { $0.id == change.record.id }.flatMap(change.reversed) }
            if !back.isEmpty {
                if isDown { try await store.wait(kind, back) } else { let _: Outcome = try await store.save(kind, back) }
            }
            return changes.count - back.count
        }
    }

    private struct Saved: Decodable { let batch: String }
    private struct Refusal: Decodable { let error: String }
    /// The answer 409, with the reason of the web app.
    private struct Conflict: Error { let message: String }

    private func add(_ new: Waiting) async throws -> Outcome {
        guard canEdit(new.kind) else { throw Failure.readOnly }
        do {
            let batch = try await create(new)
            try? await load(new.kind)
            return .saved(batch: batch)
        } catch Failure.unreachable {
            try updateOutbox { $0.waiting.append(new) }
            return .waiting
        }
    }

    private func save(_ kind: RecordKind, _ changes: [RecordChange]) async throws -> Outcome {
        guard canEdit(kind) else { throw Failure.readOnly }
        do {
            // An older change of the same record goes first.
            try await sendWaiting()
            let batch = try await patch(kind, changes)
            try? await load(kind)
            return .saved(batch: batch)
        } catch Failure.unreachable {
            try wait(kind, changes)
            return .waiting
        }
    }

    private func wait(_ kind: RecordKind, _ changes: [RecordChange]) throws {
        try updateOutbox { outbox in
            for change in changes {
                let index = outbox.waiting.firstIndex { !$0.isNew && $0.kind == kind && $0.change.record.id == change.record.id }
                guard let index else { outbox.waiting.append(Waiting(kind: kind, isNew: false, change: change)); continue }
                // The first change knows the version that the web app has.
                outbox.waiting[index].change.values.merge(change.values) { $1 }
                outbox.waiting[index].change.name = change.name ?? outbox.waiting[index].change.name
                outbox.waiting[index].change.text = change.text ?? outbox.waiting[index].change.text
            }
        }
    }

    /// Sends each waiting change. One that the web app refuses becomes a problem and does not stop the others.
    private func sendWaiting() async throws {
        for waiting in try outbox().waiting {
            var problem: Problem?
            do {
                _ = waiting.isNew ? try await create(waiting) : try await patch(waiting.kind, [waiting.change])
            } catch let error as Failure where error != .unreachable && error != .newerFormat {
                problem = Problem(id: UUID(), kind: waiting.kind, change: waiting.change, message: error.localizedDescription)
            }
            try updateOutbox { outbox in
                outbox.waiting.removeAll { $0 == waiting }
                if let problem { outbox.problems.append(problem) }
            }
        }
    }

    private struct NewRecord: Encodable { let id, name: String; let values: [String: RecordValue]; let text: String }

    /// Returns the existing title if another share already saved this link.
    func saveReading(_ item: SharedItem) async throws -> String? {
        struct Receipt: Decodable { let known: Bool; let name: String }
        let body = NewRecord(id: item.id.uuidString.lowercased(), name: item.name, values: item.values, text: "")
        do {
            let receipt: Receipt = try await request("POST", RecordKind.reading.rawValue, body: body)
            return receipt.known ? receipt.name : nil
        } catch let conflict as Conflict { throw Failure.refused(conflict.message) }
    }

    private func create(_ new: Waiting) async throws -> String {
        let change = new.change, id = change.record.id
        do {
            let body = NewRecord(id: id, name: change.name ?? change.record.name, values: change.values, text: change.text ?? "")
            let saved: Saved = try await request("POST", new.kind.rawValue, body: body)
            return saved.batch
        } catch let conflict as Conflict {
            // An earlier try can have arrived, and the record can have changed since. Otherwise the name is taken.
            guard try await newest(new.kind, id) != nil else { throw Failure.refused(conflict.message) }
            return ""
        }
    }

    /// Saves on top of other people's changes when they are in other fields.
    private func patch(_ kind: RecordKind, _ changes: [RecordChange]) async throws -> String {
        struct Edit: Encodable { let id, revision: String; let values: [String: RecordValue]; let name, text: String? }
        func send(_ changes: [RecordChange]) async throws -> String {
            let edits = changes.map { Edit(id: $0.record.id, revision: $0.record.revision, values: $0.values, name: $0.name, text: $0.text) }
            let saved: Saved = try await request("PATCH", kind.rawValue, body: ["edits": edits])
            return saved.batch
        }
        do { return try await send(changes) } catch is Conflict {
            var moved: [RecordChange] = []
            for change in changes {
                guard let current = try await newest(kind, change.record.id), let next = change.moved(to: current) else { throw Failure.stale }
                moved.append(next)
            }
            do { return try await send(moved) } catch let conflict as Conflict { throw Failure.refused(conflict.message) }
        }
    }

    private func newest(_ kind: RecordKind, _ id: String) async throws -> SharedRecord? {
        let (data, status, _) = try await answer(URLRequest(url: address("\(kind.rawValue)/\(id)")))
        if status == 404 { return nil }
        guard status == 200, let record = try? JSONDecoder().decode(SharedRecord.self, from: data) else { throw Failure.unreachable }
        return record
    }

    // MARK: Requests

    /// A picture of the board. Its ID never names another picture, so one copy on the device is enough.
    public func picture(_ id: String) async -> Data? {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        let pictures = folder.appending(path: "Pictures"), file = pictures.appending(path: id + ".jpg")
        if let saved = try? Data(contentsOf: file) { return saved }
        guard let (data, response) = try? await transport(URLRequest(url: server.appending(path: "api/life/pictures/\(id)"))),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        try? FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        return data
    }

    /// Stores both copies and gives the ID for the field `picture` of a pin. The same picture gives the same ID, so a second try stores nothing twice.
    public func addPicture(_ large: Data, small: Data) async throws -> String {
        struct Stored: Decodable { let id: String }
        func put(_ method: String, _ url: URL, _ data: Data) async throws -> String {
            var request = URLRequest(url: url)
            request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
            let stored: Stored = try await change(&request, method, data)
            return stored.id
        }
        let pictures = server.appending(path: "api/life/pictures")
        let id = try await put("POST", pictures, large)
        return try await put("PUT", pictures.appending(path: id), small)
    }

    private func address(_ path: String) -> URL { server.appending(path: "api/records/\(path)") }

    private func load(_ kind: RecordKind) async throws {
        if var existing = copy(kind), let cursor = existing.cursor {
            var deltaRequest = URLRequest(url: address(kind.rawValue).appending(queryItems: [URLQueryItem(name: "since", value: String(cursor))]))
            if let state = existing.state { deltaRequest.setValue(state, forHTTPHeaderField: "If-None-Match") }
            let (data, status, state) = try await answer(deltaRequest)
            if status == 304 { return }
            if status == 200 {
                let delta: DeltaCopy
                do {
                    delta = try JSONDecoder().decode(DeltaCopy.self, from: data)
                } catch Failure.newerFormat {
                    throw Failure.newerFormat
                } catch {
                    throw Failure.unreachable
                }
                if delta.delta == true, let cursor = delta.cursor, let changed = delta.changed, let deleted = delta.deleted {
                    if !changed.isEmpty || !deleted.isEmpty {
                        let removed = Set(deleted)
                        let updated = Dictionary(uniqueKeysWithValues: changed.map { ($0.id, $0) })
                        var merged = existing.records.filter { !removed.contains($0.id) && updated[$0.id] == nil }
                        merged.append(contentsOf: changed)
                        existing.records = merged
                    }
                    existing.cursor = cursor
                    existing.editable = delta.editable
                    if let similar = delta.similar { existing.similar = similar }
                    existing.state = state
                    try write(existing, to: kind.rawValue)
                    copies[kind] = existing
                    return
                }
                // Older servers ignore `?since=` and return the full copy.
                var full: Copy
                do {
                    full = try JSONDecoder().decode(Copy.self, from: data)
                } catch Failure.newerFormat {
                    throw Failure.newerFormat
                } catch {
                    throw Failure.unreachable
                }
                full.state = state
                try write(full, to: kind.rawValue)
                copies[kind] = full
                return
            }
            if status != 410 { throw Failure.unreachable }
        }
        var request = URLRequest(url: address(kind.rawValue))
        if let state = copy(kind)?.state { request.setValue(state, forHTTPHeaderField: "If-None-Match") }
        let (data, status, state) = try await answer(request)
        if status == 304 { return }
        guard status == 200 else { throw Failure.unreachable }
        var copy: Copy
        do {
            copy = try JSONDecoder().decode(Copy.self, from: data)
        } catch Failure.newerFormat {
            throw Failure.newerFormat
        } catch {
            throw Failure.unreachable
        }
        copy.state = state
        try write(copy, to: kind.rawValue)
        copies[kind] = copy
    }

    private func request<Body: Encodable, Answer: Decodable>(_ method: String, _ path: String, body: Body) async throws -> Answer {
        var request = URLRequest(url: address(path))
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await change(&request, method, JSONEncoder().encode(body))
    }

    private func change<Answer: Decodable>(_ request: inout URLRequest, _ method: String, _ body: Data) async throws -> Answer {
        request.httpMethod = method
        request.setValue("1", forHTTPHeaderField: "X-Sjel")
        request.httpBody = body
        let (data, status, _) = try await answer(request)
        if status == 200, let answer = try? JSONDecoder().decode(Answer.self, from: data) { return answer }
        // Any other answer comes from something in front of the web app, or from a web app in trouble.
        guard (400..<500).contains(status), let refusal = try? JSONDecoder().decode(Refusal.self, from: data) else { throw Failure.unreachable }
        if status == 409 { throw Conflict(message: refusal.error) }
        throw Failure.refused(refusal.error)
    }

    private func answer(_ request: URLRequest) async throws -> (Data, Int, String?) {
        guard let (data, response) = try? await transport(request), let http = response as? HTTPURLResponse else { throw Failure.unreachable }
        return (data, http.statusCode, http.value(forHTTPHeaderField: "ETag"))
    }

    /// One piece of work after the other. Two at once could send the same waiting change twice.
    private func inOrder<T: Sendable>(_ work: @escaping @Sendable (RecordStore) async throws -> T) async throws -> T {
        let before = last
        let task = Task { [self] in
            await before?.value
            return try await work(self)
        }
        last = Task { _ = try? await task.value }
        return try await task.value
    }

    // MARK: Files

    private func file(_ name: String) -> URL { folder.appending(path: "\(name).json") }

    /// An unreadable copy counts as none, because the next refresh loads it again.
    private func copy(_ kind: RecordKind) -> Copy? {
        if let copy = copies[kind] { return copy }
        let copy = (try? Data(contentsOf: file(kind.rawValue))).flatMap { try? JSONDecoder().decode(Copy.self, from: $0) }
        guard let copy, copy.schema <= Self.format else { return nil }
        copies[kind] = copy
        return copy
    }

    /// An unreadable outbox throws, because only this device has these changes.
    private func outbox() throws -> Outbox {
        let url = file("outbox")
        guard let stamp = OutboxStamp.of(url) else {
            cachedOutbox = nil
            return Outbox()
        }
        if let cachedOutbox, cachedOutbox.stamp == stamp { return cachedOutbox.value }
        let decoded = try JSONDecoder().decode(Outbox.self, from: Data(contentsOf: url))
        cachedOutbox = (stamp, decoded)
        return decoded
    }

    private func updateOutbox(_ change: (inout Outbox) -> Void) throws {
        var outbox = try outbox()
        change(&outbox)
        try write(outbox, to: "outbox")
        cachedOutbox = OutboxStamp.of(file("outbox")).map { ($0, outbox) }
    }

    private func write(_ value: some Encodable, to name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // An iPhone can read it after the first unlock, for work in the background.
        try JSONEncoder().encode(value).write(to: file(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
