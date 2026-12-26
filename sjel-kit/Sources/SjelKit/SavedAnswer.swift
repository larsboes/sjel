import Foundation

/// An answer of the web app that this device keeps, to open at once and without a connection. Read-only.
public protocol HomelabAnswer: Sendable {
    /// Below the address of the web app, such as `api/projects`.
    static var path: String { get }
    /// The name of the copy in the folder of the app.
    static var fileName: String { get }
    /// When the homelab made it.
    var savedAt: Date { get }
    /// - Parameter askedAt: the time on this device when it asked. Nil for the copy.
    static func read(_ data: Data, askedAt: Date?) throws(HomelabFailure) -> Self
    /// What to show and to keep of a new answer. Without an own version, that is the answer as it came.
    /// - Parameter saved: the copy on the device.
    func kept(over saved: Self?, data: Data) throws -> (answer: Self, file: Data)
}

extension HomelabAnswer {
    public func kept(over saved: Self?, data: Data) throws -> (answer: Self, file: Data) { (self, data) }

    /// An older copy shows its age.
    public func isOld(now: Date = .now) -> Bool { now.timeIntervalSince(savedAt) > 24 * 3600 }

    /// Reads the format number first, so a newer format never looks like a broken answer.
    static func decode<Answer: Decodable>(_ type: Answer.Type, schema: Int, from data: Data) throws(HomelabFailure) -> Answer {
        guard let version = try? JSONDecoder().decode(AnswerFormat.self, from: data) else { throw .unreachable }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard version.schema == schema, let answer = try? decoder.decode(type, from: data) else { throw .unsupported }
        return answer
    }
}

private struct AnswerFormat: Decodable { let schema: Int }

public enum HomelabFailure: LocalizedError, Equatable, Sendable {
    case unreachable, unsupported, noAccess
    /// The web app answers, but the homelab does not know the content now.
    case noData
    /// The web app answered, but this device could not change its copy.
    case notSaved
    public var errorDescription: String? {
        switch self {
        case .unreachable: "Sjel’s web app does not answer. Check Tailscale."
        case .unsupported: "The homelab sends a newer format. Update Sjel."
        case .noAccess: "This device has no access to Sjel’s web app."
        case .noData: "The homelab has no live data."
        case .notSaved: "This device cannot change its saved copy. Check the free storage."
        }
    }
    /// For a tile. The top of the screen has the whole sentence.
    public var short: String {
        switch self {
        case .unreachable: "No connection"
        case .unsupported: "Update Sjel"
        case .noAccess: "No access"
        case .noData: "No live data"
        case .notSaved: "Not saved"
        }
    }
}

/// Loads one answer and keeps it in one file, as it came. Only a complete answer that this app understands replaces the copy.
/// The answer 403 deletes it, because this device lost its access.
public actor SavedAnswer<Answer: HomelabAnswer> {
    private let address: URL
    private let file: URL
    private let transport: RecordStore.Send
    /// What counts instead of the file, after the file could not be changed. A widget can write the file too, so nothing else stays in memory.
    private var instead: Answer??
    private var running: Task<Result<Answer, HomelabFailure>, Never>?

    /// - Parameter folder: must be private to the app, because the copies name projects, trips and places.
    public init(server: URL, folder: URL, send: RecordStore.Send? = nil) {
        self.init(server: server, file: folder.appending(path: Answer.fileName), send: send)
    }

    /// - Parameter file: the copy, for an answer that the app shares with its widgets.
    public init(server: URL, file: URL, send: RecordStore.Send? = nil) {
        address = server.appending(path: Answer.path)
        self.file = file
        transport = send ?? HomelabSession.send(timeout: 10)
    }

    /// The copy on the device. Nil before the first answer. An unreadable file counts as none, because the next refresh loads it again.
    public func saved() -> Answer? {
        if let instead { return instead }
        return (try? Data(contentsOf: file)).flatMap { try? Answer.read($0, askedAt: nil) }
    }

    /// Loads it again. A second call waits for the first, so an older answer never replaces a newer one.
    /// After `notSaved`, `saved` still gives the new answer until the app ends.
    public func refresh() async throws(HomelabFailure) -> Answer {
        if let running { return try await running.value.get() }
        let task = Task { () async -> Result<Answer, HomelabFailure> in
            do throws(HomelabFailure) { return .success(try await load()) } catch { return .failure(error) }
        }
        running = task
        defer { running = nil }
        return try await task.value.get()
    }

    private func load() async throws(HomelabFailure) -> Answer {
        let askedAt = Date.now
        guard let (data, response) = try? await transport(URLRequest(url: address)), let status = (response as? HTTPURLResponse)?.statusCode else {
            throw HomelabFailure.unreachable
        }
        if status == 403 {
            // Also when the file cannot go now, nothing shows it again. The next refusal tries again.
            instead = .some(nil)
            if FileManager.default.fileExists(atPath: file.path) {
                do { try FileManager.default.removeItem(at: file) } catch { throw .notSaved }
            }
            throw HomelabFailure.noAccess
        }
        guard status == 200 else { throw HomelabFailure.unreachable }
        let new = try Answer.read(data, askedAt: askedAt), before = saved()
        instead = .some(new)
        do {
            let kept = try new.kept(over: before, data: data)
            instead = .some(kept.answer)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // An iPhone can read it after the first unlock, for work in the background.
            try kept.file.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            instead = nil
            return kept.answer
        } catch { throw .notSaved }
    }
}

enum HomelabSession {
    /// Asks without a cache and never follows a redirect, because that could send an action a second time.
    static func send(timeout: TimeInterval) -> RecordStore.Send {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        return { try await session.data(for: $0) }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
