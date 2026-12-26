import Foundation

/// Writes `status` and `due` on a task note, as the Task rules allow (`Resources/Rules/Task rules.md`).
/// Every edit returns its inverse, so the caller can undo it.
public enum TaskNoteEdit {
    public enum Failure: LocalizedError {
        case notATask, changedElsewhere(String)
        public var errorDescription: String? {
            switch self {
            case .notATask: "This note has no task frontmatter. Open it in Obsidian."
            case let .changedElsewhere(key): "The note’s \(key) changed after Today read it. Refresh Today and try again."
            }
        }
    }

    /// Field values keyed by frontmatter key. An empty string means the key has no value.
    public typealias Fields = [String: String]

    /// Sets `changes` when the note still holds `expected`. Returns the values it replaced.
    @discardableResult
    public static func apply(_ changes: Fields, expecting expected: Fields, to url: URL) throws -> Fields {
        var coordinationError: NSError?
        var result: Result<Fields, Error> = .failure(Failure.notATask)
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) { url in
            result = Result {
                let text = try String(contentsOf: url, encoding: .utf8)
                guard let fields = Frontmatter.fields(text), fields["type"] == "task" else { throw Failure.notATask }
                for (key, value) in expected.sorted(by: { $0.key < $1.key }) where (fields[key] ?? "") != value {
                    throw Failure.changedElsewhere(key)
                }
                guard let updated = Frontmatter.setting(changes.mapValues { Optional($0) }, in: text, quote: false) else { throw Failure.notATask }
                try updated.write(to: url, atomically: true, encoding: .utf8)
                return changes.keys.reduce(into: Fields()) { $0[$1] = fields[$1] ?? "" }
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }
}
