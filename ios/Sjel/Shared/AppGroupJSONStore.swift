import Foundation
import LearningKit
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Generic ISO-8601 JSON store backed by the shared App Group container (with Application Support fallback).
struct AppGroupJSONStore<Value: Codable & Sendable>: Sendable {
    static var defaultAppGroupID: String { "group.io.github.larsboes.sjel" }

    let fileURL: URL
    let widgetKinds: [String]
    private let makeDefault: @Sendable () -> Value

    init(
        fileName: String,
        appGroupID: String = AppGroupJSONStore.defaultAppGroupID,
        fallbackSubfolder: String = "Shared",
        widgetKinds: [String] = [],
        fileURL: URL? = nil,
        defaultValue: @escaping @Sendable () -> Value
    ) {
        self.widgetKinds = widgetKinds
        self.makeDefault = defaultValue

        if let fileURL {
            self.fileURL = fileURL
        } else if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            self.fileURL = groupURL.appendingPathComponent(fileName)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.fileURL = base
                .appendingPathComponent("Sjel", isDirectory: true)
                .appendingPathComponent(fallbackSubfolder, isDirectory: true)
                .appendingPathComponent(fileName)
        }
    }

    func load() -> Value {
        (try? LearningStateFile.read(Value.self, at: fileURL)) ?? makeDefault()
    }

    @discardableResult
    func update(_ edit: (inout Value) throws -> Void) throws -> Value {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let value = try LearningStateFile.update(at: fileURL, initial: makeDefault(), edit)
        #if canImport(WidgetKit)
        for kind in widgetKinds {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
        #endif
        return value
    }
}
