#if DEBUG
import Foundation
import Synchronization

/// A stand-in for the web app in tests: one list for every kind, revisions that count up, and a connection that can fail.
/// It answers as `web/README.md#records` says, but knows only the rules that a test needs.
public final class SampleRecordServer: Sendable {
    public enum Line: Sendable { case up, down, losesAnswers }
    public struct State: Sendable {
        public var line = Line.up
        public var records: [SharedRecord] = []
        public var editable = true
        public var schema = 1
        public var requests: [String] = []
        public var notModified = 0
        /// What the web app says about tasks that may be about the same thing.
        public var similar: [String: [String]]?
        /// The large copies of the board, by their ID.
        public var pictures: [String: Data] = [:]
        /// The records before the last change, for undo.
        fileprivate var before: [SharedRecord] = []
        fileprivate var after: [SharedRecord] = []
    }
    public let state = Mutex(State())

    public init(_ records: SharedRecord...) { state.withLock { $0.records = records } }

    public func set(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
    public func record(_ id: String) -> SharedRecord? { state.withLock { $0.records.first { $0.id == id } } }
    /// A change from another device.
    public func change(_ id: String, _ values: [String: RecordValue]) { state.withLock { Self.apply(id, values, name: nil, in: &$0) } }

    private static func apply(_ id: String, _ values: [String: RecordValue], name: String?, text: String? = nil, in state: inout State) {
        let index = state.records.firstIndex { $0.id == id }!, old = state.records[index]
        var fields = old.fields
        for (field, value) in values { fields[field] = value == .text("") ? nil : Int(value.text ?? "").map(RecordValue.whole) ?? value }
        state.records[index] = SharedRecord(id: id, name: name ?? old.name, revision: "\(Int(old.revision)! + 1)", fields: fields, text: text ?? old.text)
    }

    /// A store that talks to this server and keeps its copy in a new temporary folder.
    public func store() -> RecordStore {
        RecordStore(server: URL(string: "https://sjel.example")!, folder: .temporaryDirectory.appending(path: "records-\(UUID().uuidString)"), send: send)
    }

    @Sendable public func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try state.withLock { state in
            if state.line == .down { throw URLError(.notConnectedToInternet) }
            let method = request.httpMethod ?? "GET"
            state.requests.append(method)
            let (status, body) = try Self.answer(request, method, &state)
            if state.line == .losesAnswers, method != "GET" { throw URLError(.networkConnectionLost) }
            let tag = "\"\(state.records.map { $0.id + $0.revision }.joined())\(state.editable)\""
            let unchanged = method == "GET" && request.value(forHTTPHeaderField: "If-None-Match") == tag
            if unchanged { state.notModified += 1 }
            let response = HTTPURLResponse(url: request.url!, statusCode: unchanged ? 304 : status, httpVersion: nil, headerFields: ["ETag": tag])!
            return (unchanged ? Data() : body, response)
        }
    }

    private struct All: Encodable { let schema: Int; let kind: String; let editable: Bool; let records: [SharedRecord]; let similar: [String: [String]]? }
    private struct Edits: Decodable {
        struct Edit: Decodable { let id, revision: String; let values: [String: RecordValue]; let name, text: String? }
        let edits: [Edit]
    }
    private struct New: Decodable { let id, name: String; let values: [String: RecordValue]; let text: String }

    private static func answer(_ request: URLRequest, _ method: String, _ state: inout State) throws -> (Int, Data) {
        func refuse(_ status: Int, _ message: String) throws -> (Int, Data) { (status, try JSONEncoder().encode(["error": message])) }
        let id = request.url!.lastPathComponent
        if method == "GET" {
            if RecordKind(rawValue: id) != nil { return (200, try JSONEncoder().encode(All(schema: state.schema, kind: id, editable: state.editable, records: state.records, similar: state.similar))) }
            return try state.records.first { $0.id == id }.map { (200, try JSONEncoder().encode($0)) } ?? refuse(404, "gone")
        }
        guard request.value(forHTTPHeaderField: "X-Sjel") == "1" else { return try refuse(403, "The header X-Sjel is missing.") }
        if request.url!.path().contains("/api/life/pictures") {
            guard request.value(forHTTPHeaderField: "Content-Type") == "image/jpeg", let body = request.httpBody, body.starts(with: [0xFF, 0xD8]) else { return try refuse(422, "The picture is not a complete JPEG file.") }
            let stored = method == "POST" ? "picture-\(state.pictures.count + 1)" : id
            if method == "POST" { state.pictures[stored] = body } else if state.pictures[stored] == nil { return try refuse(404, "This picture does not exist.") }
            return (200, try JSONEncoder().encode(["id": stored]))
        }
        if id == "undo" {
            var kept = 0
            for id in Set((state.before + state.after).map(\.id)) {
                func one(_ records: [SharedRecord]) -> SharedRecord? { records.first { $0.id == id } }
                let old = one(state.before), made = one(state.after), now = one(state.records)
                guard old != made else { continue }
                guard now == made else { kept += 1; continue }
                let back = old.map { SharedRecord(id: id, name: $0.name, revision: now.map { "\(Int($0.revision)! + 1)" } ?? $0.revision, fields: $0.fields, text: $0.text) }
                if let index = state.records.firstIndex(where: { $0.id == id }) { state.records.replaceSubrange(index...index, with: back.map { [$0] } ?? []) } else if let back { state.records.append(back) }
            }
            return (200, try JSONEncoder().encode(["kept": kept]))
        }
        func validSize(_ values: [String: RecordValue]) -> Bool {
            for key in ["width_cm", "depth_cm", "height_cm"] {
                guard let value = values[key] else { continue }
                guard case .text = value else { return false }
            }
            return true
        }
        let before = state.records
        if method == "DELETE" {
            guard state.records.contains(where: { $0.id == id }) else { return try refuse(404, "gone") }
            state.records.removeAll { $0.id == id }
        } else if method == "POST" {
            let new = try JSONDecoder().decode(New.self, from: request.httpBody!)
            guard validSize(new.values) else { return try refuse(422, "Dimensions must be text.") }
            if state.records.contains(where: { $0.id == new.id }) { return try refuse(409, "This ID is taken.") }
            if state.records.contains(where: { $0.name == new.name }) { return try refuse(409, "This name is taken.") }
            state.records.append(SharedRecord(id: new.id, name: new.name, revision: "1", fields: new.values, text: new.text))
        } else {
            let edits = try JSONDecoder().decode(Edits.self, from: request.httpBody!).edits
            for edit in edits {
                guard validSize(edit.values) else { return try refuse(422, "Dimensions must be text.") }
                guard let now = state.records.first(where: { $0.id == edit.id }) else { return try refuse(404, "gone") }
                if now.revision != edit.revision { return try refuse(409, "stale") }
                if edit.values["weight_g"]?.text == "heavy" { return try refuse(422, "Weight must be a whole number.") }
            }
            for edit in edits { apply(edit.id, edit.values, name: edit.name, text: edit.text, in: &state) }
        }
        (state.before, state.after) = (before, state.records)
        return (200, try JSONEncoder().encode(["batch": "b"]))
    }
}
#endif
