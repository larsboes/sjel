import Foundation
import Testing
@testable import SjelKit

struct ExtensibilityTests {
    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 3600)!
        return cal
    }()

    private func date(year: Int = 2026, month: Int = 12, day: Int = 26, hour: Int, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func olderSettingsKeepTheirValuesWhenAppearanceIsAdded() throws {
        var prefs = try #require(SjelPreferences.decodeCanonical(#"{"readyMinutes":73,"macCardOpacity":0.55}"#))
        #expect(prefs == SjelPreferences(readyMinutes: 73, macCardOpacity: 0.55))
        prefs.density = .compact
        prefs.backdropMode = .solar
        prefs.accentPreset = .sage
        let encoded = try #require(prefs.encodeCanonical())
        #expect(SjelPreferences.decodeCanonical(encoded) == prefs)
    }

    @Test func preferencesRoundTripClampsAndMirrors() {
        var prefs = SjelPreferences(
            departureLeadMinutes: 5,
            eventLeadMinutes: 120,
            readyMinutes: 45,
            stationBufferMinutes: 15,
            sleepNeedHours: 14.0,
            windDownHour: 22,
            mutedQuietAreas: ["playing"],
            macCardOpacity: 0.1
        )
        prefs.clamp()
        #expect(prefs.departureLeadMinutes == 10)
        #expect(prefs.sleepNeedHours == 11.0)
        #expect(prefs.macCardOpacity == 0.35)

        let json = prefs.encodeCanonical()
        #expect(json != nil)
        #expect(SjelPreferences.decodeCanonical(json!) == prefs)

        // Canonical output stays identical across repeated encodes (important for SjelSync).
        #expect(prefs.encodeCanonical() == json)

        let suiteName = "sjel.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        prefs.save(to: defaults)
        #expect(SjelPreferences.load(from: defaults) == prefs)
    }

    @Test func composerHonorsPreferencesAndMutedQuietAreas() {
        let now = date(hour: 10, minute: 0)
        let dep = MomentContext.Timed(title: "ICE 100", start: date(hour: 11, minute: 30))
        let ctx = MomentContext(
            now: now,
            calendar: calendar,
            place: .atMac,
            nextDeparture: dep,
            playing: "Rain",
            missingAccess: ["Calendar"]
        )

        // Default 60 min lead: 90 min away is a card, not a lead.
        let defaultMoments = MomentComposer.compose(ctx)
        #expect(defaultMoments.first(where: { $0.kind == .departure })?.prominence == .card)
        #expect(defaultMoments.contains(where: { $0.kind == .playing }))

        // Custom 120 min lead + mute quiet "playing" + attempt to mute "access" (must remain).
        let custom = SjelPreferences(
            departureLeadMinutes: 120,
            mutedQuietAreas: ["playing", "access"]
        )
        let customMoments = MomentComposer.compose(ctx, preferences: custom)
        #expect(customMoments.first(where: { $0.kind == .departure })?.prominence == .lead)
        #expect(!customMoments.contains(where: { $0.kind == .playing }))
        #expect(customMoments.contains(where: { $0.kind == .access }))
    }

    /// The callers pass only the context, so the settings must work from there.
    @Test func settingsReachTodayAndTheWidgets() {
        let now = date(hour: 10, minute: 0), departs = date(hour: 11, minute: 30)
        func context(_ preferences: SjelPreferences) -> MomentContext {
            MomentContext(now: now, calendar: calendar, place: .away, nextDeparture: .init(title: "ICE 100", start: departs), preferences: preferences)
        }
        let early = SjelPreferences(departureLeadMinutes: 120)
        #expect(TodayBoard(context: context(.init()), feed: nil).lead.moment?.prominence == .card)
        #expect(TodayBoard(context: context(early), feed: nil).lead.moment?.prominence == .lead)

        // The widget needs an entry at the time when the departure starts to lead.
        let journey = TodayBoard.Journey(trip: "Sample", code: "ICE 100", origin: "Alpha", destination: "Beta", departs: departs, arrives: date(hour: 13, minute: 0))
        let start = date(hour: 9, minute: 0)
        func dates(_ preferences: SjelPreferences?) -> [Date] {
            NowTimeline.moments(NowInput(journeys: [journey], knowsTrips: true, preferences: preferences), feed: nil, now: start, calendar: calendar).map(\.date)
        }
        #expect(dates(early).contains(date(hour: 9, minute: 30)) && !dates(nil).contains(date(hour: 9, minute: 30)))
        #expect(dates(nil).contains(date(hour: 10, minute: 30)))
    }

    @Test func aWidgetFileOfAnOlderAppStillOpens() throws {
        let input = try JSONDecoder().decode(NowInput.self, from: Data(#"{"journeys":[],"knowsTrips":true}"#.utf8))
        #expect(input.knowsTrips && input.preferences == nil)
    }

    @Test func cardSpecMomentProviderPlugsIntoComposer() {
        let now = date(hour: 10, minute: 0)
        let card = CardSpec(
            id: "disk-check-1",
            kind: .choice,
            title: "Clean old build cache?",
            subtitle: "4.2 GB reclaimable",
            source: "disk-check",
            createdAt: now,
            urgent: true,
            actions: [.init(actionID: "card.answer", title: "Clean", value: "clean", isPrimary: true)]
        )
        let ctx = MomentContext(now: now, calendar: calendar, place: .atMac)
        let moments = MomentComposer.compose(ctx, preferences: SjelPreferences(), providers: [CardSpecMomentProvider(cards: [card])])
        #expect(moments.first?.title == "Clean old build cache?")
        #expect(moments.first?.prominence == .lead)
    }

    @MainActor
    @Test func actionRegistryEnforcesConfirmationAndWritesBoundedAudit() async {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "sjel-audit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let auditURL = tempDir.appending(path: "actions.jsonl")
        let registry = SjelActionRegistry(auditURL: auditURL, maxAuditLines: 10)

        registry.register(SjelAction(id: "job.retry", title: "Retry job", risk: .remoteWrite)) { target, _ in
            .success("retried \(target ?? "none")")
        }

        let unconfirmed = await registry.execute(id: "job.retry", targetID: "42", source: "ios.today", confirmed: false)
        #expect(unconfirmed == .needsConfirmation(SjelAction(id: "job.retry", title: "Retry job", risk: .remoteWrite)))

        let confirmed = await registry.execute(id: "job.retry", targetID: "42", source: "ios.today", confirmed: true)
        #expect(confirmed == .completed(note: "retried 42"))

        let unknown = await registry.execute(id: "does.not.exist", source: "mac.palette")
        #expect(unknown == .unknownAction("does.not.exist"))

        let events = registry.readAuditEvents()
        #expect(events.count == 3)
        #expect(events.map(\.outcome) == ["needs_confirmation", "ok", "unknown"])
    }

    @MainActor
    @Test func cardSpecStoreValidatesVersionsActionsExpiryAndResponses() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "sjel-cards-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let now = date(hour: 12, minute: 0)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // All 8 kinds decode cleanly.
        for kind in CardSpec.Kind.allCases {
            let sample = CardSpec(id: "k-\(kind.rawValue)", kind: kind, title: kind.rawValue, source: "test", createdAt: now)
            let data = try encoder.encode(sample)
            let decoded = try decoder.decode(CardSpec.self, from: data)
            #expect(decoded.kind == kind)
        }

        let valid = CardSpec(
            id: "nq-1",
            kind: .choice,
            title: "Night queue failed check",
            subtitle: "Choose next step",
            source: "night-queue",
            createdAt: now,
            actions: [.init(actionID: "card.answer", title: "Retry", value: "retry", isPrimary: true)]
        )
        let badVersion = CardSpec(version: 99, id: "v99", kind: .list, title: "Future", source: "test", createdAt: now)
        let badAction = CardSpec(
            id: "bad-act",
            kind: .choice,
            title: "Untrusted",
            source: "test",
            createdAt: now,
            actions: [.init(actionID: "shell.exec", title: "Run")]
        )
        let expired = CardSpec(
            id: "old",
            kind: .list,
            title: "Expired",
            source: "test",
            createdAt: now.addingTimeInterval(-3600),
            expiresAt: now.addingTimeInterval(-60)
        )

        try encoder.encode(valid).write(to: tempDir.appending(path: "valid.json"))
        try encoder.encode(badVersion).write(to: tempDir.appending(path: "v99.json"))
        try encoder.encode(badAction).write(to: tempDir.appending(path: "bad.json"))
        try encoder.encode(expired).write(to: tempDir.appending(path: "old.json"))

        let store = CardSpecStore(directory: tempDir)
        let loaded = store.loadCards(allowedActionIDs: ["card.answer"], now: now)
        #expect(loaded.map(\.id) == ["nq-1"])

        try store.writeResponse(CardSpecResponse(cardID: "nq-1", actionID: "card.answer", value: "retry", answeredAt: now, source: "test"))
        let afterAnswer = store.loadCards(allowedActionIDs: ["card.answer"], now: now)
        #expect(afterAnswer.first?.isResolved == true)
        #expect(afterAnswer.first?.resolvedValue == "retry")
        #expect(CardSpecMomentProvider(cards: afterAnswer).moments(in: MomentContext(now: now, calendar: calendar, place: .atMac), preferences: .init()).isEmpty)
    }
}
