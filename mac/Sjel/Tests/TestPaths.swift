import Foundation
@testable import Sjel

/// Paths in the checkout. Tests run inside the XCTest runner, so the working directory is not the repo.
enum TestPaths {
    /// The Sjel repository root (`mac/Sjel/Tests/` is three folders below it).
    static let repo = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}
