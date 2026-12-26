import Foundation

public enum PhotoReviewStorage {
    public static func stateDirectory(applicationSupport: URL = .applicationSupportDirectory) -> URL {
        if applicationSupport == .applicationSupportDirectory { checkNotTesting() }
        let legacy = applicationSupport.appending(path: "Smiverk/PhotoReview", directoryHint: .isDirectory)
        let current = applicationSupport.appending(path: "Sjel/PhotoReview", directoryHint: .isDirectory)
        migrateLegacyStateIfNeeded(from: legacy, to: current)
        return current
    }

    /// Stops a `swift test` run that reaches the real `Application Support/Sjel/PhotoReview` folder.
    /// Tests pass a temporary folder instead. Debug builds only.
    private static func checkNotTesting() {
        #if DEBUG
        let name = ProcessInfo.processInfo.processName
        if name == "xctest" || name.hasPrefix("swiftpm-testing") {
            preconditionFailure("A test reached the real Photo Review state folder. Pass a temporary folder.")
        }
        #endif
    }

    @discardableResult
    static func migrateLegacyStateIfNeeded(from legacy: URL, to destination: URL, fileManager: FileManager = .default) -> Bool {
        guard fileManager.fileExists(atPath: legacy.path) else { return false }
        if fileManager.fileExists(atPath: destination.path) {
            let existing = (try? fileManager.contentsOfDirectory(atPath: destination.path)) ?? ["non-empty"]
            guard existing.isEmpty else { return false }
            try? fileManager.removeItem(at: destination)
        }
        do {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(),
                                            withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            try fileManager.moveItem(at: legacy, to: destination)
            return true
        } catch {
            return false
        }
    }
}
