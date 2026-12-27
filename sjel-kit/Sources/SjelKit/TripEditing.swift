import SwiftUI

/// The changes of the trip on screen. The homelab applies them, and the model then loads the trip again.
extension TripModel {
    /// Moves a stop to the end of another day.
    public func move(_ stop: TripPlan.Stop, to day: TripPlan.Day) async {
        guard let trip, trip.canEdit, let id = trip.homelabID, let revision = trip.revision, let item = stop.itemID, let target = day.dayID else { return }
        let name = trip.plan.dayName(day)
        await edit { await $0.change(id, base: revision, summary: "Move \(stop.name) to \(name)", [.moveItem(itemID: item, dayID: target)]) }
    }

    public func undoLastEdit() async {
        guard let trip, let id = trip.homelabID, let revision = trip.revision else { return }
        await edit(isUndo: true) { await $0.undo(id, revision: revision) }
    }

    /// Sends an open edit again, for the trip as it is on screen now.
    public func again(_ edit: TripEdit) async {
        guard let revision = trip?.revision else { return }
        await self.edit { await $0.again(edit.id, base: revision) }
    }

    public func discard(_ edit: TripEdit) async {
        do { try await editor?.discard(edit.id) } catch { editing.problem = "This device could not remove the change from its list." }
        await readEdits()
    }

    private func edit(isUndo: Bool = false, _ work: (TripEditor) async -> TripEditOutcome) async {
        guard let editor, !editing.isSaving else { return }
        editing = TripEditing(isSaving: true)
        switch await work(editor) {
        case .saved: editing.justSaved = !isUndo
        case .conflict(let conflict): editing.conflict = conflict
        case .refused(let reason): editing.problem = reason
        case .noAccess: editing.problem = HomelabFailure.noAccess.localizedDescription
        case .unconfirmed: editing.problem = "The homelab did not confirm the change."
        }
        // After a conflict too, so that the owner decides with the trip as it is now.
        await refresh()
        editing.isSaving = false
    }

    /// What the file of the editor says about the trip on screen.
    func readEdits() async {
        guard let editor, let trip, let id = trip.homelabID, let revision = trip.revision else { return (editing.open, editing.undoable) = ([], nil) }
        do {
            let open = try await editor.open(id), undoable = try await editor.undoable(id, revision: revision)
            (editing.open, editing.undoable) = (open, undoable)
        } catch { editing.problem = "This device cannot read its list of changes, so it sends none." }
    }
}

public struct TripEditing: Equatable, Sendable {
    public internal(set) var isSaving = false
    /// The last edit was saved a moment ago, so its undo shows beside the trip.
    public internal(set) var justSaved = false
    public internal(set) var undoable: TripEdit?
    /// Not in the trip, or perhaps not.
    public internal(set) var open: [TripEdit] = []
    public internal(set) var problem: String?
    public var conflict: TripEditConflict?
}

extension TripPlan {
    /// "Friday 3 May", on the clock of the trip.
    func dayName(_ day: Day) -> String { TripTime.style(.dateTime.weekday(.wide).day().month(.wide), calendar.timeZone).format(day.date) }
}

/// The commands of a stop, for its context menu.
public struct TripStopMenu: View {
    let stop: TripPlan.Stop
    let day: TripPlan.Day
    let trips: TripModel

    public init(stop: TripPlan.Stop, day: TripPlan.Day, trips: TripModel) { (self.stop, self.day, self.trips) = (stop, day, trips) }

    public var body: some View {
        if let trip = trips.trip, trip.canEdit, stop.itemID != nil {
            Menu("Move to", systemImage: "calendar") {
                ForEach(trip.plan.days.filter { $0.dayID != nil && $0.dayID != day.dayID }) { target in
                    Button([trip.plan.dayName(target), target.title].compactMap { $0 }.joined(separator: " · ")) {
                        Task { await trips.move(stop, to: target) }
                    }
                }
            }
            .disabled(trips.editing.isSaving)
        } else if let locked = trips.trip?.locked {
            Text(locked)
        }
        if let edit = trips.editing.undoable {
            Button("Undo \(edit.summary)", systemImage: "arrow.uturn.backward") { Task { await trips.undoLastEdit() } }
                .disabled(trips.editing.isSaving)
        }
    }
}

/// What happened to the changes of this device. It shows nothing while all is well.
public struct TripEditNotice: View {
    @Bindable var trips: TripModel

    public init(trips: TripModel) { self.trips = trips }

    public var body: some View {
        let editing = trips.editing
        Group {
            if editing.isSaving || editing.problem != nil || !editing.open.isEmpty || editing.justSaved && editing.undoable != nil {
                SjelCard {
                    if editing.isSaving {
                        HStack(spacing: SjelSpacing.s) { ProgressView().controlSize(.small); Text("Saving…").foregroundStyle(SjelText.secondary) }
                    } else if editing.justSaved, let edit = editing.undoable {
                        line(edit.summary, detail: "Saved", systemImage: "checkmark.circle") {
                            Button("Undo") { Task { await trips.undoLastEdit() } }.accessibilityIdentifier("sjel.trip.undo")
                        }
                    }
                    if let problem = editing.problem { Label(problem, systemImage: "exclamationmark.triangle") }
                    ForEach(editing.open) { edit in
                        line(edit.summary, detail: edit.state == .notSaved ? "Not saved" : "Not confirmed", systemImage: "clock.arrow.circlepath") {
                            Button("Do It Again") { Task { await trips.again(edit) } }
                            Button("Discard", role: .destructive) { Task { await trips.discard(edit) } }
                        }
                    }
                    .disabled(editing.isSaving)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("sjel.trip.edits")
            }
        }
        .sheet(item: $trips.editing.conflict) { conflict in
            SjelTripConflictSheet(conflict: conflict) {
                trips.editing.conflict = nil
                Task { await trips.again(conflict.edit) }
            } onDiscard: {
                trips.editing.conflict = nil
                Task { await trips.discard(conflict.edit) }
            }
            #if os(iOS)
            .presentationDetents([.medium, .large])
            #else
            .frame(width: 440)
            #endif
        }
    }

    private func line(_ title: String, detail: String, systemImage: String, @ViewBuilder buttons: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            SjelRow(title, detail: detail, systemImage: systemImage) { EmptyView() }
            HStack(spacing: SjelSpacing.s) { buttons() }.buttonStyle(.bordered)
        }
    }
}
