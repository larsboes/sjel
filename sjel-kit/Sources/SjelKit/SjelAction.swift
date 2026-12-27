import Foundation

/// One typed action that Today, ⌘K, Search, Widgets, Shortcuts, or a `CardSpec` button can invoke.
public struct SjelAction: Identifiable, Sendable, Equatable {
    public enum Risk: String, Sendable, Codable {
        case read
        case localWrite
        case remoteWrite
        case destructive
    }

    public var id: String
    public var title: String
    public var systemImage: String
    public var risk: Risk
    /// Optional fallback route when the action opens a screen.
    public var route: SjelRoute?

    public var requiresConfirmation: Bool {
        risk == .remoteWrite || risk == .destructive
    }

    public init(
        id: String,
        title: String,
        systemImage: String = "bolt",
        risk: Risk = .read,
        route: SjelRoute? = nil
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.risk = risk
        self.route = route
    }
}

/// One audited action execution appended to Sjel's bounded JSONL action log.
public struct SjelActionEvent: Codable, Sendable, Equatable {
    public var timestamp: Date
    public var source: String
    public var actionID: String
    public var targetID: String?
    public var confirmed: Bool
    public var outcome: String
    public var note: String?

    public init(
        timestamp: Date = .now,
        source: String,
        actionID: String,
        targetID: String? = nil,
        confirmed: Bool,
        outcome: String,
        note: String? = nil
    ) {
        self.timestamp = timestamp
        self.source = source
        self.actionID = actionID
        self.targetID = targetID
        self.confirmed = confirmed
        self.outcome = outcome
        self.note = note
    }
}

public enum SjelActionResult: Sendable, Equatable {
    case completed(note: String? = nil)
    case needsConfirmation(SjelAction)
    case unknownAction(String)
    case refused(reason: String)
    case failed(reason: String)
}

/// Central, tiny registry for typed actions across both apps.
/// Enforces risk confirmation rules and records every execution to an optional JSONL audit file.
@MainActor
public final class SjelActionRegistry {
    public typealias Handler = @MainActor (_ targetID: String?, _ payload: [String: String]) async -> Result<String?, Error>

    private struct Entry {
        let action: SjelAction
        let handler: Handler
    }

    private var entries: [String: Entry] = [:]
    private let auditURL: URL?
    private let maxAuditLines: Int

    public init(auditURL: URL? = nil, maxAuditLines: Int = 500) {
        self.auditURL = auditURL
        self.maxAuditLines = max(maxAuditLines, 10)
    }

    public var actions: [SjelAction] {
        entries.values.map(\.action).sorted { $0.id < $1.id }
    }

    public func action(id: String) -> SjelAction? {
        entries[id]?.action
    }

    public func isRegistered(id: String) -> Bool {
        entries[id] != nil
    }

    public func register(_ action: SjelAction, handler: @escaping Handler) {
        entries[action.id] = Entry(action: action, handler: handler)
    }

    @discardableResult
    public func execute(
        id: String,
        targetID: String? = nil,
        payload: [String: String] = [:],
        source: String,
        confirmed: Bool = false
    ) async -> SjelActionResult {
        guard let entry = entries[id] else {
            appendAudit(SjelActionEvent(
                source: source, actionID: id, targetID: targetID,
                confirmed: confirmed, outcome: "unknown"
            ))
            return .unknownAction(id)
        }
        if entry.action.requiresConfirmation && !confirmed {
            appendAudit(SjelActionEvent(
                source: source, actionID: id, targetID: targetID,
                confirmed: false, outcome: "needs_confirmation"
            ))
            return .needsConfirmation(entry.action)
        }
        do {
            let note = try await entry.handler(targetID, payload).get()
            appendAudit(SjelActionEvent(
                source: source, actionID: id, targetID: targetID,
                confirmed: confirmed, outcome: "ok", note: note
            ))
            return .completed(note: note)
        } catch {
            appendAudit(SjelActionEvent(
                source: source, actionID: id, targetID: targetID,
                confirmed: confirmed, outcome: "failed", note: error.localizedDescription
            ))
            return .failed(reason: error.localizedDescription)
        }
    }

    /// Reads the recorded audit events (newest last). Returns empty if no audit file exists.
    public func readAuditEvents() -> [SjelActionEvent] {
        guard let auditURL, let text = try? String(contentsOf: auditURL, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").compactMap { line in
            try? decoder.decode(SjelActionEvent.self, from: Data(line.utf8))
        }
    }

    private func appendAudit(_ event: SjelActionEvent) {
        guard let auditURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(event),
              let line = String(data: data, encoding: .utf8)
        else { return }
        do {
            try FileManager.default.createDirectory(
                at: auditURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            var lines: [String] = []
            if let existing = try? String(contentsOf: auditURL, encoding: .utf8) {
                lines = existing.split(separator: "\n").map(String.init)
            }
            lines.append(line)
            if lines.count > maxAuditLines {
                lines = Array(lines.suffix(maxAuditLines))
            }
            let content = lines.joined(separator: "\n") + "\n"
            try content.write(to: auditURL, atomically: true, encoding: .utf8)
        } catch {
            // Audit failure must never crash the UI.
        }
    }
}
