import XCTest
@testable import Sjel

final class RelevanceCuePlannerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func plan(
        trips: [DateInterval] = [],
        bedtime: Date? = nil,
        windDownMinutes: Int = 30,
        flowBlockEnd: Date? = nil
    ) -> [RelevanceCue] {
        RelevanceCuePlanner.planCues(
            now: now,
            trips: trips,
            bedtime: bedtime,
            windDownMinutes: windDownMinutes,
            flowBlockEnd: flowBlockEnd
        )
    }

    func testUpcomingLegOpensBeforeDepartureAndEndsOnArrival() {
        let departs = now.addingTimeInterval(2 * 3600)
        let arrives = departs.addingTimeInterval(3 * 3600)
        let cues = plan(trips: [DateInterval(start: departs, end: arrives)])
        XCTAssertEqual(cues, [
            RelevanceCue(kind: .transitLeg, start: departs.addingTimeInterval(-RelevanceCuePlanner.transitLeadTime), end: arrives),
        ])
    }

    func testLegInProgressStaysRelevantAndFinishedOrFarLegsAreDropped() {
        let inProgress = DateInterval(start: now.addingTimeInterval(-1800), end: now.addingTimeInterval(1800))
        let finished = DateInterval(start: now.addingTimeInterval(-7200), end: now.addingTimeInterval(-60))
        let farAway = DateInterval(start: now.addingTimeInterval(3 * 86400), end: now.addingTimeInterval(3 * 86400 + 3600))
        let cues = plan(trips: [finished, inProgress, farAway])
        XCTAssertEqual(cues.map(\.kind), [.transitLeg])
        XCTAssertEqual(cues.first?.end, inProgress.end)
    }

    func testBedtimeWindowCoversWindDownAndTrailingHalfHour() {
        let bedtime = now.addingTimeInterval(4 * 3600)
        let cues = plan(bedtime: bedtime, windDownMinutes: 45)
        XCTAssertEqual(cues, [
            RelevanceCue(kind: .bedtime, start: bedtime.addingTimeInterval(-45 * 60), end: bedtime.addingTimeInterval(RelevanceCuePlanner.bedtimeTrailing)),
        ])
    }

    func testActiveFlowBlockIsRelevantUntilItEnds() {
        let end = now.addingTimeInterval(20 * 60)
        XCTAssertEqual(plan(flowBlockEnd: end), [RelevanceCue(kind: .flowBlock, start: now, end: end)])
        XCTAssertEqual(plan(flowBlockEnd: now.addingTimeInterval(-1)), [])
    }

    func testQuietOutsideAnyWindow() {
        XCTAssertEqual(plan(), [])
        XCTAssertEqual(plan(bedtime: now.addingTimeInterval(-3600)), [])
    }

    func testCuesAreSortedByStart() {
        let bedtime = now.addingTimeInterval(10 * 3600)
        let leg = DateInterval(start: now.addingTimeInterval(3600), end: now.addingTimeInterval(7200))
        let cues = plan(trips: [leg], bedtime: bedtime, flowBlockEnd: now.addingTimeInterval(600))
        XCTAssertEqual(cues.map(\.kind), [.flowBlock, .transitLeg, .bedtime])
    }
}

@MainActor
final class OnDeviceIntelligenceFallbackTests: XCTestCase {
    func testQuickNoteFallbackUsesHeadingAndInlineTags() {
        let meta = OnDeviceIntelligence.fallbackQuickNoteMeta(for: "# Call the landlord\n\nAsk about the heating repair. #flat")
        XCTAssertEqual(meta?.title, "Call the landlord")
        XCTAssertEqual(meta?.tags.contains("flat"), true)
    }

    func testStreamingWithoutTextReturnsNothing() async {
        var partials: [OnDeviceIntelligence.QuickNoteMeta] = []
        let meta = await OnDeviceIntelligence.streamQuickNoteMeta(for: "   \n") { partials.append($0) }
        XCTAssertNil(meta)
        XCTAssertTrue(partials.isEmpty)
    }

    func testStreamingFallsBackDeterministicallyWhenModelIsUnavailable() async throws {
        try XCTSkipIf(OnDeviceIntelligence.isAvailable, "Apple Intelligence is available; output isn't deterministic.")
        let note = "# Train to Munich\n\nBook the ICE for Friday. #travel"
        var partials: [OnDeviceIntelligence.InboxTriageSuggestion] = []
        let suggestion = await OnDeviceIntelligence.streamInboxTriage(for: note) { partials.append($0) }
        XCTAssertEqual(suggestion, OnDeviceIntelligence.fallbackInboxTriage(for: note))
        XCTAssertEqual(partials, suggestion.map { [$0] })
    }
}

final class GearItemAnalyzerTests: XCTestCase {
    func testClothingAndBrandSizeExtraction() {
        let result = GearItemAnalyzer.fallbackClassify(
            visionLabels: ["jacket", "outerwear"],
            ocrText: "PATAGONIA\nMade in Vietnam\nSize: L\nNavy"
        )
        XCTAssertEqual(result.category, "clothing")
        XCTAssertEqual(result.brand, "PATAGONIA")
        XCTAssertEqual(result.size, "Size: L")
        XCTAssertEqual(result.color, "Navy")
        XCTAssertTrue(result.name.contains("PATAGONIA"))
    }

    func testFootwearEUSizeExtraction() {
        let result = GearItemAnalyzer.fallbackClassify(
            visionLabels: ["sneaker", "shoe"],
            ocrText: "New Balance\nEU 43\nGrey"
        )
        XCTAssertEqual(result.category, "footwear")
        XCTAssertEqual(result.size, "EU 43")
        XCTAssertEqual(result.color, "Grey")
    }

    func testAPartOfAWordIsNoEvidence() {
        let text = GearItemAnalyzer.fallbackClassify(visionLabels: [], ocrText: "that escaped string\nimportant and covered")
        XCTAssertEqual([text.category, text.color], ["other", ""])
        XCTAssertEqual(GearItemAnalyzer.fallbackClassify(visionLabels: ["sweatshirt"], ocrText: "").category, "clothing")
        XCTAssertEqual(GearItemAnalyzer.fallbackClassify(visionLabels: ["structure"], ocrText: "").name, "", "without a finding there is no name")
    }
}
