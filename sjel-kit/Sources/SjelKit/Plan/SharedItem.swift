import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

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

    /// Keep a link shared as words or as a hyperlink, even if the app also sent its preview image.
    public static func sharedText(_ words: [NSAttributedString], link: URL?) -> (text: String, link: URL?) {
        var link = link
        let text = words.map(\.string).first { !$0.isEmpty } ?? ""
        for line in words where link == nil {
            #if os(iOS) || os(macOS)
            line.enumerateAttribute(.link, in: NSRange(location: 0, length: line.length)) { value, _, stop in
                let url = value as? URL ?? (value as? String).flatMap { URL(string: $0) }
                if let url, ["http", "https"].contains(url.scheme?.lowercased()) { link = url; stop.pointee = true }
            }
            #endif
            if link == nil { link = PlanCapture(line.string).link }
        }
        let title = link.map { text.replacing($0.absoluteString, with: "") } ?? text
        return (title.trimmingCharacters(in: .whitespacesAndNewlines), link)
    }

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
    struct Refusal: Codable, Sendable {
        let item: SharedItem
        let message: String
    }

    static let readingSaved = Notification.Name("sjel.reading.saved")
    static let readingRefused = Notification.Name("sjel.reading.refused")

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

    /// Send the first share first. Its title and reason become the originals for a repeated link.
    private func copies<Value: Decodable>(_ type: Value.Type, extension suffix: String) -> [Value] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        var matches: [(created: Date, url: URL)] = []
        for file in files where file.pathExtension == suffix {
            let created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate
            matches.append((created ?? .distantPast, file))
        }
        matches.sort {
            if $0.created == $1.created { return $0.url.lastPathComponent < $1.url.lastPathComponent }
            return $0.created < $1.created
        }
        return matches.compactMap { try? JSONDecoder().decode(type, from: Data(contentsOf: $0.url)) }
    }

    public func items() -> [SharedItem] { copies(SharedItem.self, extension: "json") }
    func refusals() -> [Refusal] { copies(Refusal.self, extension: "refused") }
    func discard(_ refusal: Refusal) throws { try FileManager.default.removeItem(at: file(refusal.item, ".refused")) }

    /// Sends one item. A refusal goes back to the editor, or waits for review in Reading after an offline save.
    /// - Parameter keepsOutbox: the store stays after this call and sends later what waits. The store of the share sheet does not.
    @discardableResult
    public func send(_ item: SharedItem, to store: RecordStore, keepsOutbox: Bool, replay: Bool = false) async throws -> Outcome {
        // The server joins equivalent URLs and keeps each reason. The queue owns retries, even on a new device without a copy.
        if item.kind == .reading {
            do {
                let known = try await store.saveReading(item)
                remove(item)
                await MainActor.run { NotificationCenter.default.post(name: Self.readingSaved, object: nil) }
                return known.map(Outcome.known) ?? .saved
            } catch RecordStore.Failure.unreachable { return .waiting }
            catch RecordStore.Failure.refused(let message) {
                if replay {
                    let data = try JSONEncoder().encode(Refusal(item: item, message: message))
                    try data.write(to: file(item, ".refused"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    await MainActor.run { NotificationCenter.default.post(name: Self.readingRefused, object: nil) }
                }
                remove(item)
                throw RecordStore.Failure.refused(message)
            }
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
            do { try await send(item, to: store, keepsOutbox: true, replay: true) }
            catch RecordStore.Failure.refused where item.kind == .reading { continue }
            catch { problems.append("\(item.name): \(error.localizedDescription)") }
        }
        return problems
    }
}
