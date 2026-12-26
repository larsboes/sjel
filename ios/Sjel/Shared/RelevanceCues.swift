import Foundation
import SoundscapeKit
#if canImport(WidgetKit) && canImport(RelevanceKit)
import RelevanceKit
import WidgetKit
#endif

/// A time window in which a Sjel widget is contextually useful (Smart Stack relevance).
/// The app plans and saves cues; the widget extension reads them in `relevance()`.
struct RelevanceCue: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        case transitLeg
        case bedtime
        case flowBlock
    }

    let kind: Kind
    let start: Date
    let end: Date

    /// App Group file shared by the app (writer) and the widget extension (reader).
    static let store = AppGroupJSONStore<[RelevanceCue]>(fileName: "relevance-cues.json") { [] }

    /// Widget kinds whose relevance depends on the saved cues.
    static let widgetKinds = [SoundscapeSharedStore.widgetKind]
}

#if canImport(WidgetKit) && canImport(RelevanceKit)
extension RelevanceCue {
    var widgetAttribute: WidgetRelevanceAttribute<Void> {
        let kind: RelevantContext.DateKind = self.kind == .transitLeg ? .scheduled : .default
        return WidgetRelevanceAttribute(context: .date(interval: DateInterval(start: start, end: end), kind: kind))
    }

    /// Relevance attributes for cues that haven't ended yet.
    static func currentWidgetAttributes(now: Date = Date()) -> [WidgetRelevanceAttribute<Void>] {
        store.load().filter { $0.end > now }.map(\.widgetAttribute)
    }
}
#endif
