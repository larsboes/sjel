import Foundation

/// Something that another app shared, on its way to the web app.
public struct SharedItem: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable, Identifiable {
        case reading, event, task, idea, board
        public var id: Self { self }
        public var title: String { rawValue.capitalized }
        public var symbol: String {
            switch self {
            case .reading: SjelWebArea.reading.symbol
            case .event: "ticket"
            case .task: PlanCapture.Kind.task.symbol
            case .idea: PlanCapture.Kind.idea.symbol
            case .board: "photo.on.rectangle.angled"
            }
        }
        var records: RecordKind {
            switch self {
            case .reading: .reading
            case .event: .events
            case .task, .idea: .tasks
            case .board: .pins
            }
        }
    }
    /// The ID of the record, so a second try adds nothing twice.
    public let id: UUID
    public let kind: Kind
    public let name: String
    public let values: [String: RecordValue]

    /// Keep private links and common credentials off the queue. The server validates each submission again.
    public static func canRead(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased()), url.user() == nil, url.password() == nil,
              url.absoluteString.utf16.count <= 2000, var host = url.host()?.lowercased() else { return false }
        if host.hasSuffix(".") { host.removeLast() }
        guard host.contains("."), !host.contains(":"), !host.allSatisfy({ $0.isNumber || $0 == "." }),
              ![".local", ".localhost", ".internal", ".lan", ".home.arpa", ".ts.net"].contains(where: host.hasSuffix) else { return false }
        for part in [url.query(), url.fragment()].compactMap({ $0 }) {
            for pair in part.split(separator: "&") {
                let key = String(pair.prefix { $0 != "=" }).removingPercentEncoding ?? ""
                if key.contains(/(?i)(?:^|[-_])(?:key|apikey|token|password|credential|signature|sig|auth|secret|jwt)$/) { return false }
            }
        }
        return true
    }

    /// - Parameters:
    ///   - isTyped: the owner wrote the text, so a task and an idea take a day or a time from it. `Friday` in the title of a page is no date.
    ///   - values: what the page said about an event. A task and an idea keep only the link.
    public init(id: UUID = UUID(), kind: Kind, text: String, isTyped: Bool = true, link: URL?, values: [String: RecordValue] = [:], verdict: PlanEvent.Verdict? = nil, reason: String = "", now: Date = .now, calendar: Calendar = .current) {
        (self.id, self.kind) = (id, kind)
        let reads = isTyped && [.task, .idea].contains(kind)
        let capture = PlanCapture(text, now: now, calendar: calendar, ignoring: reads ? [] : Set(PlanCapture.Part.allCases))
        if kind == .reading {
            let title = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            name = title.isEmpty ? link?.absoluteString ?? "" : title
        } else { name = capture.recordName }
        var fields: [String: RecordValue]
        switch kind {
        case .reading:
            #if os(macOS)
            fields = ["source": "Mac"]
            #else
            fields = ["source": "iPhone"]
            #endif
            let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reason.isEmpty { fields["reason"] = .text(reason) }
        case .event:
            fields = values
            if let verdict { fields["verdict"] = .text(verdict.rawValue) }
        case .board: fields = capture.title.isEmpty ? [:] : ["line": .text(text.trimmingCharacters(in: .whitespacesAndNewlines))]
        case .task, .idea: fields = capture.values(kind == .idea ? .idea : .task, calendar: calendar)
        }
        if let link, ["http", "https"].contains(link.scheme?.lowercased()) { fields["url"] = .text(link.absoluteString) }
        self.values = fields
    }

    /// A picture for the board. The words say why it is there, and may be empty.
    public init(id: UUID = UUID(), picture: SharedPicture, why: String) {
        (self.id, kind) = (id, .board)
        let why = why.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = PlanCapture(why, ignoring: Set(PlanCapture.Part.allCases)).recordName.prefix(80)
        name = first.isEmpty ? "Picture" : String(first)
        // The board finds the place. It takes only the shape from here.
        values = ["why": .text(why), "width": .text(String(Self.width)), "height": .text(String(Int((Double(Self.width) * min(1.6, max(0.6, picture.ratio))).rounded())))].filter { $0.value != "" }
    }
    /// `WIDTH` and `sizeFor` in `web/src/lib/life/layout.ts` own the shape of a new pin.
    private static let width = 240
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

    private func file(_ item: SharedItem, _ end: String = ".json") -> URL { folder.appending(path: item.id.uuidString + end) }
    private static let large = ".jpg", small = "-small.jpg"

    public func keep(_ item: SharedItem, picture: SharedPicture? = nil) throws {
        if item.kind == .reading {
            guard let raw = item.values["url"]?.text, let url = URL(string: raw), SharedItem.canRead(url) else {
                throw RecordStore.Failure.refused("Choose a public web link without login details or tokens, up to 2,000 characters.")
            }
            guard (item.values["reason"]?.text?.utf16.count ?? 0) <= 4000 else { throw RecordStore.Failure.refused("Shorten the reason before saving.") }
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The app can also send while the iPhone is locked.
        func write(_ data: Data, _ end: String) throws { try data.write(to: file(item, end), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        // The item comes last, so it never stands there without its picture.
        if let picture {
            try write(picture.large, Self.large)
            try write(picture.small, Self.small)
        }
        try write(JSONEncoder().encode(item), ".json")
    }

    private func remove(_ item: SharedItem) { for end in [".json", Self.large, Self.small] { try? FileManager.default.removeItem(at: file(item, end)) } }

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
        // The server joins equivalent URLs and keeps each reason. The queue owns retries, even on a new device without a copy.
        if item.kind == .reading {
            do {
                let known = try await store.saveReading(item)
                remove(item)
                return known.map(Outcome.known) ?? .saved
            } catch RecordStore.Failure.unreachable { return .waiting }
        }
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
            remove(item)
            return .known(same.name)
        }
        var values = item.values
        if let large = try? Data(contentsOf: file(item, Self.large)) {
            // The outbox has no pictures, so without a connection the item waits here.
            do { values["picture"] = .text(try await store.addPicture(large, small: Data(contentsOf: file(item, Self.small)))) } catch RecordStore.Failure.unreachable { return .waiting }
        }
        let outcome = try await store.add(kind, name: item.name, values: values, id: item.id)
        if outcome == .waiting, !keepsOutbox { return .waiting }
        remove(item)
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
