import Foundation
import SwiftUI

/// Declarative card payload shared by custom features, scripts, `night-queue`, and agents.
/// Carries only typed fields, optional `sjel://` routes, and registered `SjelAction` IDs—never code.
public struct CardSpec: Identifiable, Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public enum Kind: String, Codable, Sendable, CaseIterable {
        case leg
        case day
        case item
        case place
        case comparison
        case choice
        case trend
        case list
    }

    public struct Row: Identifiable, Codable, Sendable, Equatable {
        public var id: String
        public var label: String
        public var value: String?
        public var detail: String?

        public init(id: String = UUID().uuidString, label: String, value: String? = nil, detail: String? = nil) {
            self.id = id
            self.label = label
            self.value = value
            self.detail = detail
        }
    }

    public struct ActionRef: Identifiable, Codable, Sendable, Equatable {
        public var id: String { actionID + (value.map { ":\($0)" } ?? "") }
        public var actionID: String
        public var title: String
        public var value: String?
        public var routeURL: String?
        public var isPrimary: Bool?

        public var route: SjelRoute? {
            routeURL.flatMap(URL.init(string:)).flatMap(SjelRoute.init(url:))
        }

        public init(actionID: String, title: String, value: String? = nil, routeURL: String? = nil, isPrimary: Bool? = nil) {
            self.actionID = actionID
            self.title = title
            self.value = value
            self.routeURL = routeURL
            self.isPrimary = isPrimary
        }
    }

    public var version: Int
    public var id: String
    public var kind: Kind
    public var title: String
    public var subtitle: String?
    /// Producer name, e.g. `"night-queue"`, `"disk-check"`, or `"pi"`.
    public var source: String
    public var createdAt: Date
    public var expiresAt: Date?
    public var urgent: Bool
    /// Sorting score used when surfaced on Today (default sits below critical alerts).
    public var priority: Int
    public var routeURL: String?
    public var rows: [Row]
    public var actions: [ActionRef]
    public var resolvedAt: Date?
    public var resolvedValue: String?

    public var route: SjelRoute? {
        routeURL.flatMap(URL.init(string:)).flatMap(SjelRoute.init(url:))
    }

    public var isResolved: Bool { resolvedAt != nil }

    public func isExpired(at now: Date) -> Bool {
        expiresAt.map { $0 <= now } ?? false
    }

    public init(
        version: Int = CardSpec.currentVersion,
        id: String,
        kind: Kind,
        title: String,
        subtitle: String? = nil,
        source: String,
        createdAt: Date = .now,
        expiresAt: Date? = nil,
        urgent: Bool = false,
        priority: Int = 52,
        routeURL: String? = nil,
        rows: [Row] = [],
        actions: [ActionRef] = [],
        resolvedAt: Date? = nil,
        resolvedValue: String? = nil
    ) {
        self.version = version
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.source = source
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.urgent = urgent
        self.priority = priority
        self.routeURL = routeURL
        self.rows = rows
        self.actions = actions
        self.resolvedAt = resolvedAt
        self.resolvedValue = resolvedValue
    }
}

/// Written back to `<cardsDir>/responses/<cardID>.json` when a user acts on a `CardSpec`.
public struct CardSpecResponse: Codable, Sendable, Equatable {
    public var cardID: String
    public var actionID: String
    public var value: String?
    public var answeredAt: Date
    public var source: String

    public init(cardID: String, actionID: String, value: String? = nil, answeredAt: Date = .now, source: String) {
        self.cardID = cardID
        self.actionID = actionID
        self.value = value
        self.answeredAt = answeredAt
        self.source = source
    }
}

/// Reads validated `CardSpec` JSON files from a local inbox folder and writes responses.
/// Any script, cron job, or agent can drop a `.json` file into `directory` without rebuilding Sjel.
public struct CardSpecStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// Default local inbox folder under Application Support (`Sjel/Cards`).
    public static func defaultDirectory() -> URL {
        URL.applicationSupportDirectory.appending(path: "Sjel/Cards", directoryHint: .isDirectory)
    }

    /// Loads valid, current-version cards. Rejects malformed files, unknown versions, and
    /// cards containing unregistered action IDs when `allowedActionIDs` is supplied.
    public func loadCards(allowedActionIDs: Set<String>? = nil, now: Date = .now) -> [CardSpec] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let responses = loadResponses()

        return urls
            .filter { $0.pathExtension.lowercased() == "json" }
            .compactMap { url -> CardSpec? in
                guard let data = try? Data(contentsOf: url),
                      var card = try? decoder.decode(CardSpec.self, from: data),
                      card.version == CardSpec.currentVersion,
                      !card.isExpired(at: now)
                else { return nil }
                if let allowed = allowedActionIDs {
                    guard card.actions.allSatisfy({ allowed.contains($0.actionID) }) else { return nil }
                }
                if let response = responses[card.id] {
                    card.resolvedAt = response.answeredAt
                    card.resolvedValue = response.value ?? response.actionID
                }
                return card
            }
            .sorted { ($0.urgent ? 1 : 0, $0.priority, $0.createdAt) > ($1.urgent ? 1 : 0, $1.priority, $1.createdAt) }
    }

    /// Records the user's answer in `<directory>/responses/<cardID>.json`.
    public func writeResponse(_ response: CardSpecResponse) throws {
        let folder = directory.appending(path: "responses", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let safeID = response.cardID.replacingOccurrences(of: "/", with: "_")
        let url = folder.appending(path: "\(safeID).json")
        try encoder.encode(response).write(to: url, options: .atomic)
    }

    public func loadResponses() -> [String: CardSpecResponse] {
        let folder = directory.appending(path: "responses", directoryHint: .isDirectory)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var out: [String: CardSpecResponse] = [:]
        for url in urls where url.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: url),
               let response = try? decoder.decode(CardSpecResponse.self, from: data) {
                out[response.cardID] = response
            }
        }
        return out
    }
}

/// Native SwiftUI renderer for any `CardSpec` using SjelKit's shared card, row, and status components.
public struct SjelCardSpecView: View {
    public let card: CardSpec
    public let onAction: (CardSpec.ActionRef) -> Void

    public init(card: CardSpec, onAction: @escaping (CardSpec.ActionRef) -> Void) {
        self.card = card
        self.onAction = onAction
    }

    public var body: some View {
        SjelCard {
            HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
                Image(systemName: symbol(for: card.kind))
                    .foregroundStyle(card.urgent ? Color.orange : Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.title).font(.headline)
                    if let subtitle = card.subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.subheadline).foregroundStyle(SjelText.secondary)
                    }
                }
                Spacer(minLength: 0)
                Text(card.source)
                    .font(.footnote)
                    .foregroundStyle(SjelText.secondary)
            }

            if !card.rows.isEmpty {
                VStack(spacing: SjelSpacing.xs) {
                    ForEach(card.rows) { row in
                        HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(row.label).font(.body)
                                if let detail = row.detail, !detail.isEmpty {
                                    Text(detail).font(.footnote).foregroundStyle(SjelText.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            if let value = row.value {
                                Text(value).font(.body.monospacedDigit()).foregroundStyle(SjelText.secondary)
                            }
                        }
                    }
                }
            }

            if let resolved = card.resolvedValue {
                Label("Answered: \(resolved)", systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(SjelText.secondary)
            } else if !card.actions.isEmpty {
                HStack(spacing: SjelSpacing.s) {
                    ForEach(card.actions) { action in
                        if action.isPrimary == true {
                            Button(action.title) { onAction(action) }
                                .buttonStyle(.sjelProminent)
                        } else {
                            Button(action.title) { onAction(action) }
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
    }

    private func symbol(for kind: CardSpec.Kind) -> String {
        switch kind {
        case .leg: "tram.fill"
        case .day: "calendar"
        case .item: "shippingbox"
        case .place: "mappin.and.ellipse"
        case .comparison: "rectangle.split.2x1"
        case .choice: "checklist"
        case .trend: "chart.line.uptrend.xyaxis"
        case .list: "list.bullet"
        }
    }
}
