import SjelKit
import XCTest
@testable import Sjel

@MainActor
final class TripTrackerTests: XCTestCase {
    private final class FakeActivity: TripActivity {
        var isEnabled = true
        var isRunning = false
        var state: TransitTripAttributes.ContentState?
        func show(_ attributes: TransitTripAttributes, state: TransitTripAttributes.ContentState) async { (isRunning, self.state) = (true, state) }
        func end() async { isRunning = false }
    }

    private let suite = "sjel.tests.trip-tracker"
    private let folder = URL.temporaryDirectory.appending(path: "trip-tracker-\(UUID())")
    private var arrivals: ArrivalStore { ArrivalStore(file: folder.appending(path: "Arrivals/homelab-legs.json")) }
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func leg(_ code: String = "ICE 100") -> BookedLeg {
        BookedLeg(id: code, mode: .train, tripName: "Sample", noteRelativePath: "Trips/Sample.md", code: code,
                  origin: "Alpha", destination: "Beta", departs: Date().addingTimeInterval(-600), arrives: Date().addingTimeInterval(3600))
    }

    private func tracker(_ activity: FakeActivity, now: Date = Date()) -> TripTracker {
        TripTracker(defaults: defaults, activity: activity, arrivals: arrivals, now: now) {
            BookedLegLiveStatus(code: $0.code, delayMin: 5, cancelled: false, platform: "4", platformChanged: false, zugbindungLifted: false)
        }
    }

    func testARelaunchGoesOnWithTheTrip() async {
        let activity = FakeActivity()
        let first = tracker(activity)
        await first.track(leg())
        XCTAssertEqual(first.status?.delayMin, 5)

        let second = tracker(activity)
        XCTAssertNotNil(second.tracked)
        XCTAssertEqual(second.tracked, first.tracked)
        XCTAssertTrue(second.isTracking(leg()))
    }

    func testATripThatEndedWhileSjelWasClosedStaysEnded() async {
        let activity = FakeActivity()
        await tracker(activity).track(leg())
        activity.isRunning = false
        XCTAssertNil(tracker(activity).tracked)
        // The end is saved too.
        activity.isRunning = true
        XCTAssertNil(tracker(activity).tracked)
    }

    func testTrackingWorksWithoutLiveActivities() async {
        let activity = FakeActivity()
        await tracker(activity).track(leg())
        activity.isEnabled = false
        activity.isRunning = false
        XCTAssertNotNil(tracker(activity).tracked)
    }

    func testAForgottenTripIsNotRestored() async {
        let activity = FakeActivity()
        await tracker(activity).track(leg())
        XCTAssertNil(tracker(activity, now: Date().addingTimeInterval(3600 + TripTracker.graceAfterArrival + 60)).tracked)
    }

    func testAFailedLookupKeepsTheKnownDelay() async throws {
        let trip = leg()
        var isOnline = true
        let activity = FakeActivity()
        let tracker = TripTracker(defaults: defaults, activity: activity) {
            guard isOnline else { return .scheduled($0) }
            return BookedLegLiveStatus(code: $0.code, delayMin: 30, cancelled: false, platform: "4", platformChanged: false,
                                       zugbindungLifted: true, expectedArrival: $0.arrives.addingTimeInterval(1800))
        }
        await tracker.track(trip)
        let answered = try XCTUnwrap(activity.state?.answeredAt)
        isOnline = false
        await tracker.track(trip)
        XCTAssertEqual(tracker.status?.delayMin, 30)
        XCTAssertEqual(activity.state?.answeredAt, answered, "The delay is as old as the last answer")
        XCTAssertEqual(activity.state?.bailoutHint, "Another train may be allowed. Check it first.")
        // Today shows the leg after its planned arrival.
        XCTAssertEqual([trip].underWay(live: tracker.status, now: trip.arrives.addingTimeInterval(600)), trip)
    }

    func testALateAnswerDoesNotRestartAnEndedTrip() async {
        let activity = FakeActivity()
        let (started, start) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        let tracker = TripTracker(defaults: defaults, activity: activity) { leg in
            start.finish()
            for await _ in released {}
            return BookedLegLiveStatus(code: leg.code, delayMin: 0, cancelled: false, platform: nil, platformChanged: false, zugbindungLifted: false)
        }
        let trip = leg()
        let tracking = Task { await tracker.track(trip) }
        for await _ in started {}
        await tracker.end()
        release.finish()
        await tracking.value
        XCTAssertNil(tracker.tracked)
        XCTAssertNil(tracker.status)
        XCTAssertFalse(activity.isRunning)
    }

    func testATrackedLegTakesItsNewTimes() async {
        let tracker = tracker(FakeActivity()), old = leg()
        await tracker.track(old)
        let new = BookedLeg(id: old.id, mode: .train, tripName: "Sample", noteRelativePath: nil, code: old.code, origin: "Alpha", destination: "Beta",
                            departs: old.departs.addingTimeInterval(1800), arrives: old.arrives.addingTimeInterval(1800))
        await tracker.follow([new])
        XCTAssertEqual(tracker.tracked?.leg, new)
        XCTAssertEqual(tracker.tracked?.route.departure, new.departs)
        await tracker.follow([])
        XCTAssertEqual(tracker.tracked?.leg, new, "A trip that the homelab no longer sends goes on")
    }

    // MARK: - Arrivals of homelab legs

    /// The train of the invented homelab trip, as the app gets it.
    private func homelabLeg(_ store: SavedAnswer<TripCopy>) async throws -> BookedLeg {
        let copy = try await store.refresh()
        return try XCTUnwrap(copy.trip?.legs.first { $0.title == "IC 520" }?.booked)
    }

    func testAnArrivalOfAHomelabLegIsSavedOnThisIPhone() async throws {
        let server = SampleTripServer(.answers(status: 200, SampleTripServer.trip())), store = server.store(folder: folder)
        let leg = try await homelabLeg(store), activity = FakeActivity(), tracker = tracker(activity)
        let arrived = Date(timeIntervalSince1970: leg.arrives.timeIntervalSince1970 + 12 * 60)
        for _ in 0..<2 {
            await tracker.track(leg)
            let text = try await tracker.arrive(vault: Vault(), now: arrived)
            XCTAssertTrue(text.hasPrefix("Saved on this iPhone: IC 520"), text)
            XCTAssertTrue(text.hasSuffix("+12 min"), text)
            XCTAssertNil(tracker.tracked)
            XCTAssertFalse(activity.isRunning)
        }
        let saved = try arrivals.all()
        XCTAssertEqual(saved.count, 2, "An arrival is added and replaces none")
        XCTAssertEqual(saved[0].legID, leg.id)
        XCTAssertEqual(saved[0].tripID, "00000000-0000-4000-8000-0000000000aa")
        XCTAssertEqual(saved[0].code, "IC 520")
        XCTAssertEqual(saved[0].plannedDeparture, leg.departs)
        XCTAssertEqual(saved[0].plannedArrival, leg.arrives)
        XCTAssertEqual(saved[0].arrivedAt, arrived)
        XCTAssertNil(saved[0].expectedArrival, "The source gave no arrival")
        XCTAssertEqual(saved[0].live, .init(delayMin: 5, cancelled: false, platform: "4", platformChanged: false, note: nil))

        // The lost access deletes the trip and not the arrivals, also when both are in one folder.
        server.set(.answers(status: 403, Data()))
        _ = try? await store.refresh()
        let copy = await store.saved()
        XCTAssertNil(copy)
        XCTAssertEqual(try arrivals.all(), saved)
    }

    func testAScheduleIsNotSavedAsLiveData() {
        XCTAssertNil(ArrivalStore.Arrival(leg(), status: .scheduled(leg()), arrivedAt: .now).live)
        XCTAssertNil(ArrivalStore.Arrival(leg(), status: .scheduled(leg()), arrivedAt: .now).expectedArrival)
    }

    func testAnUnreadableFileStaysAndTheTripGoesOn() async throws {
        let store = SampleTripServer(.answers(status: 200, SampleTripServer.trip())).store(folder: folder)
        let leg = try await homelabLeg(store), activity = FakeActivity(), tracker = tracker(activity)
        await tracker.track(leg)
        try FileManager.default.createDirectory(at: arrivals.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        for text in ["", "{", #"{"format": 2, "arrivals": []}"#] {
            try Data(text.utf8).write(to: arrivals.file)
            do {
                _ = try await tracker.arrive(vault: Vault())
                XCTFail("The arrival is not saved")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("not saved"), error.localizedDescription)
            }
            XCTAssertEqual(try Data(contentsOf: arrivals.file), Data(text.utf8))
            XCTAssertTrue(tracker.isTracking(leg))
            XCTAssertTrue(activity.isRunning)
        }
    }
}
