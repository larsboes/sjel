import Foundation
import Observation

/// The trip on screen with its legs.
public struct LoadedTrip: Equatable, Sendable {
    public let plan: TripPlan
    /// In travel order, also the legs without a time.
    public let legs: [TripLeg]
    /// The owner's photo, which stays in the vault.
    public let cover: URL?
    /// The ID of the trip in the web app. Nil for a plan from the vault.
    public let homelabID: String?
    public let packing: TripPacking?
    /// The revision that a change starts from. Nil for a plan from the vault.
    public var revision: Int?
    /// Why the homelab takes no change of this trip.
    public var locked: String?
    public var canEdit: Bool { revision != nil && locked == nil }

    /// The selected day, else today, else the first day.
    public func day(_ selection: Date?) -> TripPlan.Day? {
        plan.days.first { $0.date == selection } ?? plan.days.first { plan.calendar.isDateInToday($0.date) } ?? plan.days.first
    }

    /// The legs that the plan has on this day.
    public func legs(on day: TripPlan.Day) -> [TripLeg] { legs.filter { plan.calendar.isDate($0.day, inSameDayAs: day.date) } }
}

/// The trips for every screen, widget and answer of an app, so that none shows another plan.
///
/// The homelab owns the running or next trip. The device shows its copy at once and loads it again when the app opens.
/// The trip notes in the vault add only what the homelab does not have: tickets of old notes, past trips and the cover photo.
/// The old note of the homelab trip is found by its ID and shows no second time. Only an app without the homelab's address reads the plan from the vault.
@MainActor @Observable
public final class TripModel {
    /// What the vault adds. Reading it can take a while, because iCloud holds the notes.
    public struct Notes: Sendable {
        var tickets: [BookedLeg]
        var trips: [TripPlan.Summary]
        /// Only without the homelab.
        var plan: TripPlan?
        var planLegs: [BookedLeg]

        public init() { (tickets, trips, plan, planLegs) = ([], [], nil, []) }

        /// Reads files, so call it off the main actor.
        /// - Parameter allowsMissingArrival: also takes the rows without an arrival, which the iPhone cannot track.
        public static func read(root: URL, readsPlan: Bool, allowsMissingArrival: Bool = false, now: Date = .now) -> Notes {
            var notes = Notes()
            notes.tickets = BookedLeg.inTripNotes(root: root, allowsMissingArrival: allowsMissingArrival)
                .filter { $0.arrives >= now.addingTimeInterval(-TripModel.graceAfterArrival) }
            notes.trips = TripPlan.summaries(root: root)
            if readsPlan, let plan = TripPlan.current(root: root, now: now) {
                notes.plan = plan
                notes.planLegs = BookedLeg.legs(in: plan.markdown, tripName: plan.title, relativePath: plan.relativePath, allowsMissingArrival: allowsMissingArrival)
                    .sorted { $0.departs < $1.departs }
            }
            return notes
        }
    }

    /// A leg stays in the lists this long after its end.
    private nonisolated static let graceAfterArrival: TimeInterval = 4 * 3600

    private let store: SavedAnswer<TripCopy>?
    let editor: TripEditor?
    private let ticketStore: TicketStore?
    /// The tickets of this device whose journey is not over, also those that still wait for the homelab.
    public private(set) var tickets: [Ticket] = []
    public internal(set) var editing = TripEditing()
    private var notes = Notes()
    public private(set) var copy: TripCopy?
    /// Why the last refresh failed.
    public private(set) var problem: HomelabFailure?
    /// False until the copy on this device was looked for.
    public private(set) var isLoaded = false

    /// - Parameters:
    ///   - store: nil without the homelab's address.
    ///   - editor: nil when this app only shows the trip.
    ///   - tickets: nil when this app reads no tickets.
    public init(store: SavedAnswer<TripCopy>?, editor: TripEditor? = nil, tickets: TicketStore? = nil) { (self.store, self.editor, ticketStore) = (store, editor, tickets) }

    /// How a message names this device.
    private static var device: String {
        #if os(macOS)
        "Mac"
        #else
        "iPhone"
        #endif
    }

    /// False for an app that reads the plan from the vault.
    public var usesHomelab: Bool { store != nil }

    // MARK: - What the screens show

    /// The note that the homelab trip was imported from.
    private var oldNote: TripPlan.Summary? { copy?.trip.flatMap { trip in notes.trips.first { $0.tripID == trip.id } } }

    /// The tickets that only this device has, and those that a trip of the homelab has too.
    private var waitingLegs: [BookedLeg] { tickets.filter { !$0.isSaved }.flatMap(\.booked) }
    private var savedLegs: [BookedLeg] { tickets.filter(\.isSaved).flatMap(\.booked) }

    /// The running or next trip. A copy whose trip is over shows nothing.
    public var trip: LoadedTrip? {
        let trip: LoadedTrip? = if store == nil {
            notes.plan.map { LoadedTrip(plan: $0, legs: notes.planLegs.map { TripLeg($0) }, cover: $0.cover, homelabID: nil, packing: nil) }
        } else {
            copy?.trip.map { trip in
                let note = oldNote
                return LoadedTrip(plan: trip.plan, legs: TripLeg.withTickets(trip.legs, savedLegs + waitingLegs + notes.tickets, oldNote: note?.relativePath), cover: note?.cover,
                                  homelabID: trip.id, packing: trip.packing, revision: trip.revision, locked: trip.locked)
            }
        }
        return trip?.plan.phase() == .past ? nil : trip
    }

    /// The legs of the trip and every other ticket, from four hours after their end on.
    public var legs: [TripLeg] { legs(now: .now) }

    public func legs(now: Date) -> [TripLeg] {
        let all = store == nil ? notes.tickets.map { TripLeg($0) }
            : TripLeg.merged(copy?.trip?.legs ?? [], tickets: waitingLegs + notes.tickets, saved: savedLegs, oldNote: oldNote?.relativePath)
        return all.filter { $0.until > now.addingTimeInterval(-Self.graceAfterArrival) }
    }

    /// The legs with known times, for tracking, Today and the alarm.
    public var booked: [BookedLeg] { legs.compactMap(\.booked) }

    /// Notes of trips that are over. The old note of the trip on screen is not one of them, also when the trip moved to a later date.
    public var past: [TripPlan.Summary] {
        let today = Calendar.current.startOfDay(for: .now), shown = trip == nil ? nil : oldNote?.tripID
        return notes.trips.filter { $0.end < today && $0.tripID != shown }
    }

    /// "Saved yesterday." for a copy that is old, or that the homelab did not renew.
    public func age(now: Date = .now) -> String? {
        guard store != nil, let copy, problem != nil || copy.isOld(now: now) else { return nil }
        return "Saved \(copy.savedAt.formatted(.relative(presentation: .named)))."
    }

    /// One line about the copy when it is old, or when the homelab gave no new one. Nil when all is well.
    public func notice(now: Date = .now) -> String? {
        guard store != nil, isLoaded else { return nil }
        guard copy != nil else {
            return problem.map { $0 == .noAccess ? $0.localizedDescription : "No trip is saved on this \(Self.device) yet. \($0.localizedDescription)" }
        }
        return age(now: now).map { [$0, problem?.localizedDescription].compactMap { $0 }.joined(separator: " ") }
    }

    // MARK: - Loading

    /// Reads this device and the vault. The saved trip shows before the vault answers.
    /// - Parameter read: gives the notes. Its argument says whether the plan comes from the vault too.
    public func load(_ read: @Sendable (_ readsPlan: Bool) async -> Notes) async {
        if let store { copy = await store.saved() }
        isLoaded = true
        await readTickets()
        await readEdits()
        notes = await read(store == nil)
    }

    /// Loads the trip from the homelab. Without an answer the copy stays.
    public func refresh() async {
        guard let store else { return }
        // Before the trip loads, so that it has them already.
        await ticketStore?.send()
        await readTickets()
        do throws(HomelabFailure) {
            copy = try await store.refresh()
            problem = nil
            // An answer that got lost is found now. A failure leaves the edits open.
            if let editor, let id = copy?.trip?.id { _ = try? await editor.settle(id) }
        } catch {
            problem = error
            // Lost access deletes the copy, and an answer that could not be saved still shows.
            copy = await store.saved()
        }
        await readEdits()
    }

    /// Reads the file again, for example after an import.
    public func readTickets() async { tickets = (try? await ticketStore?.all()) ?? tickets }

    /// Sends a refused ticket again, into the trip that the homelab chooses.
    public func retry(_ ticket: Ticket) async {
        try? await ticketStore?.retry(ticket.id)
        await refresh()
    }
    public func discard(_ ticket: Ticket) async {
        try? await ticketStore?.discard(ticket.id)
        await readTickets()
    }

    /// The legs for the widget of the iPhone, which reads them without the app.
    public func snapshot(live: BookedLegLiveStatus?, now: Date) -> NextLegSnapshot {
        NextLegSnapshot(legs, savedAt: copy?.savedAt, live: live, now: now)
    }
}

extension BookedLeg {
    /// The legs of every trip note, by departure.
    static func inTripNotes(root: URL, allowsMissingArrival: Bool) -> [BookedLeg] {
        guard let files = FileManager.default.enumerator(at: root.appending(path: TripPlan.tripsFolder, directoryHint: .isDirectory),
                                                         includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var legs: [BookedLeg] = []
        for case let file as URL in files where file.pathExtension == "md" {
            guard let text = try? String(contentsOf: file, encoding: .utf8), text.contains("| From | To | Departs (ISO 8601) |") else { continue }
            let path = "\(TripPlan.tripsFolder)/" + file.pathComponents.suffix(files.level).joined(separator: "/")
            legs += BookedLeg.legs(in: text, tripName: file.deletingPathExtension().lastPathComponent, relativePath: path,
                                   allowsMissingArrival: allowsMissingArrival)
        }
        return legs.sorted { $0.departs < $1.departs }
    }
}
