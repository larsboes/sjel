import XCTest
@testable import Sjel

final class VaultFilenameTests: XCTestCase {
    func testSanitizeFilenameCollapsesEveryWhitespaceRun() {
        XCTAssertEqual(Vault.sanitizeFilename("Desk / Lamp"), "Desk Lamp")
        XCTAssertEqual(Vault.sanitizeFilename("a :: b\t\tc"), "a b c")
        XCTAssertEqual(Vault.sanitizeFilename("  ?*  "), "Untitled")
    }

    func testSanitizeFilenameCutsAt80WithoutTrailingSpace() {
        let name = Vault.sanitizeFilename(String(repeating: "a", count: 79) + " bcd")
        XCTAssertEqual(name, String(repeating: "a", count: 79))
    }
}
