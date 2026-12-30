import SjelKit
import SwiftUI

/// Where a booking goes: a trip with its day first, then the other trips, or a task.
struct MailTripPicker: View {
    @Binding var home: MailForm.Home?
    let choices: (fitting: [BookingTrip], others: [BookingTrip])
    /// What is missing. It stands at the top of the form, because the end can be below the edge of the window.
    let problem: String?

    var body: some View {
        Picker(selection: $home) {
            if home == nil { Text("Choose a Trip").tag(MailForm.Home?.none) }
            ForEach(choices.fitting) { row($0) }
            if !choices.others.isEmpty { Section("Other Days") { ForEach(choices.others) { row($0) } } }
            Divider()
            Text("Keep as a Task").tag(MailForm.Home?.some(.task))
        } label: {
            Text("Trip").font(.body.weight(.semibold))
            if let problem { Text(problem) }
        }
        .accessibilityIdentifier("sjel.mail.trip")
    }

    private func row(_ trip: BookingTrip) -> some View { Text(verbatim: "\(trip.title) · \(trip.dates)").tag(MailForm.Home?.some(.trip(trip.id))) }
}

/// What `mail-triage` read of a booking, to correct before it goes into the trip.
struct MailBookingRows: View {
    @Binding var booking: BookingDraft
    /// Nil until the owner chooses one.
    let trip: BookingTrip?

    var body: some View {
        Picker("Kind", selection: $booking.mode) {
            if booking.mode == nil { Text("Choose").tag(BookingDraft.Mode?.none) }
            ForEach(BookingDraft.Mode.allCases) { Text($0.title).tag(BookingDraft.Mode?.some($0)) }
        }
        .accessibilityIdentifier("sjel.mail.booking.kind")
        if booking.isStay {
            text("Name", $booking.name)
            text("Address", $booking.address)
            MailMomentRow("Check-in", day: $booking.day, time: $booking.time, start: trip?.start)
            MailMomentRow("Check-out", day: $booking.endDay, time: $booking.endTime, start: booking.day)
        } else {
            if booking.mode == .train || booking.mode == .flight { text("Number", $booking.number) }
            text("From", $booking.from)
            text("To", $booking.to)
            MailMomentRow("Departs", day: $booking.day, time: $booking.time, start: trip?.start, clock: $booking.clock, clocks: clocks)
            MailMomentRow("Arrives", day: $booking.endDay, time: $booking.endTime, start: booking.day, clock: $booking.endClock, clocks: clocks)
        }
        text("Booking code", $booking.reference)
        LabeledContent("Price") {
            HStack(spacing: SjelSpacing.s) {
                field("Price", $booking.amount).monospacedDigit()
                Picker("Currency", selection: currency) { ForEach(currencies, id: \.self) { Text($0).tag($0) } }.labelsHidden().fixedSize()
            }
        }
    }

    private var clocks: [TimeZone] { trip?.clocks(on: booking.day) ?? [] }
    private var currency: Binding<String> { Binding { booking.currency.isEmpty ? trip?.currency ?? "EUR" : booking.currency } set: { booking.currency = $0 } }
    private var currencies: [String] { Array(Set(["EUR", "USD", "GBP", "CHF", trip?.currency ?? "EUR", currency.wrappedValue])).sorted() }

    private func text(_ label: String, _ value: Binding<String>) -> some View { LabeledContent(label) { field(label, value) } }
    private func field(_ label: String, _ value: Binding<String>) -> some View {
        TextField(label, text: value, prompt: Text("Unknown")).multilineTextAlignment(.trailing).labelsHidden()
    }
}

/// A day and a time in one row, on the clock of the place. Each one can be unknown.
private struct MailMomentRow: View {
    let label: String
    @Binding var day: String
    @Binding var time: String
    /// The day that **Add Day** begins with.
    let start: String?
    @Binding var clock: String
    let clocks: [TimeZone]

    init(_ label: String, day: Binding<String>, time: Binding<String>, start: String?, clock: Binding<String> = .constant(""), clocks: [TimeZone] = []) {
        (self.label, _day, _time, self.start, _clock, self.clocks) = (label, day, time, start, clock, clocks)
    }

    var body: some View {
        LabeledContent(label) {
            HStack(spacing: SjelSpacing.s) {
                if let date = PlanDate.day(day) {
                    DatePicker("\(label), day", selection: Binding { date } set: { day = PlanDate.text(day: $0) }, displayedComponents: .date)
                } else {
                    Button("Add Day") { day = start.flatMap { PlanDate.day($0) == nil ? nil : $0 } ?? PlanDate.text(day: .now) }
                }
                if let minutes = PlanDate.minutes(time), let date = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) {
                    DatePicker("\(label), time", selection: Binding { date } set: { time = PlanDate.text(time: $0) }, displayedComponents: .hourAndMinute)
                    if !clocks.isEmpty {
                        Picker("\(label), clock", selection: Binding { clock.isEmpty ? clocks[0].identifier : clock } set: { clock = $0 }) {
                            ForEach(clocks, id: \.identifier) { Text(BookingTrip.name(of: $0)).tag($0.identifier) }
                        }
                        .fixedSize()
                        .help("The time is on the clock of this place")
                    }
                    Button("Clear the time", systemImage: "xmark.circle.fill") { time = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(SjelText.secondary)
                } else {
                    Button("Add Time") { time = "12:00" }
                }
            }
            .labelsHidden()
        }
    }
}
