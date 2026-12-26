import XCTest
@testable import Sjel

final class InboxTriageTests: XCTestCase {
    func testFallbackExtractsHeadingSummaryFolderAndTags() {
        let note = """
        ---
        type: note
        created: "2026-12-11T10:00:00Z"
        source: sjel-ios
        ---

        # Train to Munich

        Book ICE train ticket for Friday morning and confirm hotel check-in. #travel #bahn
        """

        let suggestion = OnDeviceIntelligence.fallbackInboxTriage(
            for: note,
            currentTitle: "2026-12-11_1000 Quick Note"
        )
        XCTAssertNotNil(suggestion)
        XCTAssertEqual(suggestion?.title, "Train to Munich")
        XCTAssertEqual(suggestion?.destinationFolder, "Atlas/Events/Trips")
        XCTAssertEqual(suggestion?.summary, "Book ICE train ticket for Friday morning and confirm hotel check-in.")
        XCTAssertEqual(suggestion?.tags, ["travel", "bahn"])
        XCTAssertEqual(suggestion?.isOnDeviceModel, false)
    }

    func testFallbackStripsTimestampPrefixAndRoutesByDomain() {
        let housing = OnDeviceIntelligence.fallbackInboxTriage(
            for: "Measure the living room sofa before ordering a new rug for the flat.",
            currentTitle: "2026-12-11_1430 Living Room Sofa"
        )
        XCTAssertEqual(housing?.title, "Living Room Sofa")
        XCTAssertEqual(housing?.destinationFolder, "Areas/Housing")

        let reel = """
        ---
        type: reel
        summary: "Compact espresso dialing checklist"
        source: "https://instagram.com/reel/abc"
        ---

        Great quick workflow for espresso extraction.

        [Reel](https://instagram.com/reel/abc)
        """
        let reelSuggestion = OnDeviceIntelligence.fallbackInboxTriage(for: reel, currentTitle: "Reel 2026-12-11_1200")
        XCTAssertEqual(reelSuggestion?.destinationFolder, "Resources")
        XCTAssertEqual(reelSuggestion?.summary, "Compact espresso dialing checklist")
    }

    func testFallbackReturnsNilForBlankNote() {
        XCTAssertNil(OnDeviceIntelligence.fallbackInboxTriage(for: "   \n\t  ", currentTitle: "2026-12-11_0900   "))
    }

    func testNormalizationRejectsTraversalAndCleansTagsAndTitle() {
        let fallback = OnDeviceIntelligence.InboxTriageSuggestion(
            title: "Fallback Title",
            summary: "Fallback summary",
            destinationFolder: "Projects",
            tags: ["project"],
            isOnDeviceModel: false
        )
        let normalized = OnDeviceIntelligence.normalizeInboxTriage(
            title: "\"Ship / Release: v2?\"",
            summary: "  First line\n\tsecond part  ",
            destinationFolder: "../etc/passwd",
            tags: ["#Swift!", "swift", "iOS-27", "x", "extra1", "extra2"],
            fallback: fallback,
            isOnDeviceModel: true
        )
        XCTAssertEqual(normalized.title, "Ship Release v2")
        XCTAssertEqual(normalized.summary, "First line second part")
        XCTAssertEqual(normalized.destinationFolder, "Projects")
        XCTAssertEqual(normalized.tags, ["swift", "ios-27", "extra1"])
        XCTAssertTrue(normalized.isOnDeviceModel)

        XCTAssertEqual(OnDeviceIntelligence.normalizeDestinationFolder("areas/housing/"), "Areas/Housing")
        XCTAssertNil(OnDeviceIntelligence.normalizeDestinationFolder(".."))
        XCTAssertNil(OnDeviceIntelligence.normalizeDestinationFolder("Projects/../Secret"))
    }

    func testClipboardSummaryAndApplySuggestedTags() {
        let suggestion = OnDeviceIntelligence.InboxTriageSuggestion(
            title: "Desk Lamp Warranty",
            summary: "Keep receipt for 2-year warranty claim.",
            destinationFolder: "Atlas/Items",
            tags: ["item", "warranty"],
            isOnDeviceModel: false
        )
        XCTAssertEqual(
            suggestion.clipboardSummary,
            """
            Title: Desk Lamp Warranty
            Folder: Atlas/Items
            Summary: Keep receipt for 2-year warranty claim.
            Tags: #item #warranty
            """
        )

        let original = """
        ---
        type: note
        source: sjel-ios
        ---

        # Desk Lamp Warranty
        """
        let tagged = OnDeviceIntelligence.applySuggestedTags(suggestion.tags, to: original)
        XCTAssertTrue(tagged.contains("tags:\n  - item\n  - warranty\n---\n"))

        // Idempotent when tags already exist
        XCTAssertEqual(OnDeviceIntelligence.applySuggestedTags(["other"], to: tagged), tagged)

        // Leaves notes without frontmatter untouched
        let plain = "# Plain note\nBody"
        XCTAssertEqual(OnDeviceIntelligence.applySuggestedTags(["plain"], to: plain), plain)
    }
}
